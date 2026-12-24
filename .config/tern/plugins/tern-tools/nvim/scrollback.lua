-- 由 Neovim 子进程执行（非 Tern Luau VM）：
-- 渲染只读 ANSI scrollback 内存缓冲

local file = vim.env.TERN_SCROLLBACK_FILE
local content = ''
local recorded_cmds = {}
if file and file ~= '' then
  local fd = io.open(file, 'rb')
  if fd then
    content = fd:read('*a') or ''
    fd:close()
  end
  -- 读完立即删除临时文件，后续全程在内存 scratch buffer 中浏览
  pcall(os.remove, file)

  local cmds_file = file .. '.cmds'
  local cfd = io.open(cmds_file, 'rb')
  if cfd then
    for line in cfd:lines() do
      local trimmed = line:gsub('^%s+', ''):gsub('%s+$', '')
      if trimmed ~= '' then
        recorded_cmds[#recorded_cmds + 1] = trimmed
      end
    end
    cfd:close()
  end
  pcall(os.remove, cmds_file)
end

-- 去掉末尾多余空行，避免落底在空白区
content = content:gsub('[\r\n]+$', '')

local initial_buf = vim.api.nvim_get_current_buf()
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(buf)
vim.bo[buf].bufhidden = 'wipe'
vim.bo[buf].swapfile = false
vim.bo[buf].buflisted = false
vim.wo.number = false
vim.wo.relativenumber = false
vim.wo.signcolumn = 'no'
vim.wo.foldcolumn = '0'
vim.wo.wrap = false

if initial_buf ~= buf and vim.api.nvim_buf_is_valid(initial_buf) then
  pcall(vim.api.nvim_buf_delete, initial_buf, { force = true })
end

-- 用原生 nvim_open_term 渲染 ANSI 真彩色，同时保留完整 Normal/Visual/Flash 能力
local chan = vim.api.nvim_open_term(buf, {})
if content ~= '' then
  local normalized = content:gsub('\r?\n', '\r\n')
  vim.api.nvim_chan_send(chan, normalized)
end

local function last_nonempty_line()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i = #lines, 1, -1 do
    if lines[i]:match('%S') then
      return i
    end
  end
  return 1
end

local function jump_bottom()
  if not vim.api.nvim_buf_is_valid(buf) then return end
  if vim.api.nvim_get_current_buf() ~= buf then
    pcall(vim.api.nvim_set_current_buf, buf)
  end
  local lnum = last_nonempty_line()
  pcall(vim.api.nvim_win_set_cursor, 0, { lnum, 0 })
  pcall(vim.cmd, 'normal! zb')
end

local function quit_viewer()
  vim.cmd('qa!')
end

local o = { buffer = buf, silent = true, nowait = true }

-- 退出：q / <Esc>（有搜索高亮时先清高亮，再按退出）
vim.keymap.set('n', 'q', quit_viewer, o)
vim.keymap.set('n', '<Esc>', function()
  if vim.v.hlsearch == 1 then
    vim.cmd('nohlsearch')
  else
    quit_viewer()
  end
end, o)

-- 禁止误入终端输入态（保留 s/S 给 flash.nvim）
for _, key in ipairs({ 'i', 'I', 'a', 'A', 'o', 'O', 'c', 'C', 'R', 'x', 'X', 'd', 'D', 'p', 'P' }) do
  vim.keymap.set('n', key, '<Nop>', o)
end

-- G 跳到最后一条非空输出，而非终端垫底空行
vim.keymap.set({ 'n', 'x' }, 'G', function()
  local lnum = last_nonempty_line()
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
end, o)

-- Y 复制整行（对齐 copy-mode.conf）
vim.keymap.set('n', 'Y', 'yy', o)

-- Visual 下 Enter 复制选区并退出（对齐 copy-mode.conf）
vim.keymap.set('x', '<CR>', function()
  vim.cmd('normal! y')
  vim.defer_fn(quit_viewer, 20)
end, o)

-- [ / ] 跳上/下一条提示符：
-- 1) 兼容 Starship（U+F432 = ）及其他常见提示符符号
-- 2) 兼容 Tern 原生提示符（PS1 为空白占位、capture 不含图标）：按 command_started 记录的命令序列自底向上精确对齐，
--    并用 overlay extmark 在空白占位处补显示 `❯`（不改动 buffer 文本，复制保持干净）
local prompt_ns = vim.api.nvim_create_namespace('tern_scrollback_prompts')
local starship_prompt = '\xef\x90\xb2'
local fallback_glyphs = { '\xef\x90\xb2', '❯', '➜', 'λ' }
local prompt_lines = nil ---@type integer[]?
local indexed_tick = -1

local function trim_right(s)
  return (s:gsub('%s+$', ''))
end

local function has_prefix_glyph(line)
  local stripped = line:gsub('^[ \t]+', '')
  for _, g in ipairs(fallback_glyphs) do
    if stripped:sub(1, #g) == g then
      return true, stripped:sub(#g + 1)
    end
  end
  return false, nil
end

---检查首行 rest 及其后的软换行续行是否完整拼出 cmd
---@param lines string[]
---@param lnum integer
---@param rest string
---@param cmd string
---@return boolean
local function matches_wrapped(lines, lnum, rest, cmd)
  if rest == cmd then return true end
  if #rest >= #cmd or cmd:sub(1, #rest) ~= rest then return false end

  -- 仅在命令可能超出窗口列宽发生软换行时续拼后续行
  local combined = rest
  local i = lnum + 1
  while i <= #lines and #combined < #cmd do
    local next_line = lines[i]
    if next_line == '' then break end
    -- 若剩余长度已可由当前行收尾，去尾空白后比对
    if #combined + #next_line >= #cmd then
      combined = combined .. trim_right(next_line)
      break
    end
    combined = combined .. next_line
    i = i + 1
  end
  return combined == cmd
end

---判断缓冲行是否匹配某条记录过的命令；第二返回值表示是否为 Tern 原生提示符的纯空白占位行
---@param lines string[]
---@param lnum integer
---@param cmd string
---@return boolean matched, boolean is_native_blank_prefix
local function line_matches_cmd(lines, lnum, cmd)
  local trimmed = trim_right(lines[lnum])
  if trimmed == '' then return false, false end

  -- Tern 原生提示符（_npp_reserve 通常占 1~6 个空格，其后紧跟命令正文）
  local spaces, rest = trimmed:match('^( +)(.+)$')
  if spaces and #spaces <= 6 and matches_wrapped(lines, lnum, rest, cmd) then
    return true, true
  end

  -- Starship 或常见提示符符号前缀
  local has_g, after = has_prefix_glyph(trimmed)
  if has_g and after then
    local after_cmd = after:gsub('^[ \t]+', '')
    if matches_wrapped(lines, lnum, after_cmd, cmd) then
      return true, false
    end
  end

  return false, false
end

local function index_prompts()
  if not vim.api.nvim_buf_is_valid(buf) then
    prompt_lines = {}
    return prompt_lines
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local has_text = false
  for i = #lines, 1, -1 do
    if lines[i]:match('%S') then
      has_text = true
      break
    end
  end

  -- nvim_chan_send 尚未落盘到终端缓冲时不缓存空结果
  if not has_text and content ~= '' then
    prompt_lines = nil
    indexed_tick = -1
    return {}
  end

  local found = {} ---@type table<integer, boolean>
  local native_overlay = {} ---@type integer[]

  -- 1. Starship 提示符（）直接命中
  for lnum, line in ipairs(lines) do
    if line:find(starship_prompt, 1, true) then
      found[lnum] = true
    end
  end

  -- 2. 基于 command_started 序列自底向上对齐（精准覆盖 Tern 原生提示符）
  if #recorded_cmds > 0 then
    local search_end = last_nonempty_line()
    for i = #recorded_cmds, 1, -1 do
      local cmd = recorded_cmds[i]
      for lnum = search_end, 1, -1 do
        local matched, is_native = line_matches_cmd(lines, lnum, cmd)
        if matched then
          found[lnum] = true
          if is_native then
            native_overlay[#native_overlay + 1] = lnum
          end
          search_end = lnum - 1
          break
        end
      end
      if search_end < 1 then break end
    end
  end

  -- 3. 兜底：无记录且非 Starship 时按常见提示符符号扫描
  if vim.tbl_isempty(found) then
    for lnum, line in ipairs(lines) do
      if has_prefix_glyph(line) then
        found[lnum] = true
      end
    end
  end

  local sorted = {}
  for lnum in pairs(found) do
    sorted[#sorted + 1] = lnum
  end
  table.sort(sorted)
  prompt_lines = sorted
  indexed_tick = vim.api.nvim_buf_get_changedtick(buf)

  vim.api.nvim_buf_clear_namespace(buf, prompt_ns, 0, -1)
  for _, lnum in ipairs(native_overlay) do
    pcall(vim.api.nvim_buf_set_extmark, buf, prompt_ns, lnum - 1, 0, {
      virt_text = { { '❯', 'DiagnosticOk' } },
      virt_text_pos = 'overlay',
      priority = 200,
    })
  end

  return prompt_lines
end

local function ensure_indexed()
  if not vim.api.nvim_buf_is_valid(buf) then return {} end
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  if not prompt_lines or indexed_tick ~= tick then
    return index_prompts()
  end
  return prompt_lines
end

---@param step -1|1
local function jump_prompt(step)
  local list = ensure_indexed()
  if #list == 0 then return end

  local cur = vim.api.nvim_win_get_cursor(0)[1]
  local count = vim.v.count1
  local target = nil

  if step < 0 then
    local seen = 0
    for i = #list, 1, -1 do
      if list[i] < cur then
        seen = seen + 1
        target = list[i]
        if seen >= count then break end
      end
    end
  else
    local seen = 0
    for i = 1, #list do
      if list[i] > cur then
        seen = seen + 1
        target = list[i]
        if seen >= count then break end
      end
    end
  end

  if target then
    pcall(vim.api.nvim_win_set_cursor, 0, { target, 0 })
  end
end

vim.keymap.set({ 'n', 'x' }, '[', function()
  jump_prompt(-1)
end, o)
vim.keymap.set({ 'n', 'x' }, ']', function()
  jump_prompt(1)
end, o)

-- 防止 dashboard 覆盖缓冲，并自动建立提示符索引 + 落底 + 展开铺满原窗格槽位
vim.api.nvim_create_autocmd('UIEnter', {
  once = true,
  callback = function()
    local function init_view(retry)
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if b ~= buf and vim.api.nvim_buf_is_valid(b) and vim.bo[b].filetype == 'dashboard' then
          pcall(vim.api.nvim_buf_delete, b, { force = true })
        end
      end
      index_prompts()
      if not prompt_lines and retry > 0 then
        vim.defer_fn(function()
          init_view(retry - 1)
        end, 60)
        return
      end
      jump_bottom()
    end

    vim.defer_fn(function()
      init_view(2)
    end, 30)

    -- 窗口缩放或 pip expand 触发 libvterm 重排后，重新对齐提示符行号与 overlay 标记
    local initial_expand_pending = vim.env.TERN_SCROLLBACK_EXPAND == '1'
      and vim.env.TERN_PANE ~= nil
      and vim.env.TERN_PANE ~= ''

    vim.api.nvim_create_autocmd('VimResized', {
      buffer = buf,
      callback = function()
        local should_jump = initial_expand_pending
        initial_expand_pending = false
        vim.defer_fn(function()
          index_prompts()
          if should_jump then
            jump_bottom()
          end
        end, 20)
      end,
    })

    if initial_expand_pending then
      vim.defer_fn(function()
        pcall(vim.system, { 'tern', 'ctl', 'pip', 'expand' })
      end, 40)
    end
  end,
})
