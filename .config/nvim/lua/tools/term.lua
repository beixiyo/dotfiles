-- 专用「跟随调用方目录」浮动终端：供文件树等处「在此目录开终端」复用
-- 语义不是 toggle：每次调用把同一终端切到目标 cwd（保留会话）；关闭/隐藏由终端内 q / <esc> 负责

---@class tools.term
local M = {}

local term     ---@type table?  toggleterm Terminal 实例（交互 shell，跟随 cwd）
local term_dir ---@type string? 当前 cwd
local run_term ---@type table?  一次性命令的浮窗终端（与交互 shell 分开）
local tmux_cwd_sync_ready = false
local tmux_popup_id
local tmux_job ---@type vim.SystemObj? 最近一次异步 tmux 写入

-- 每次 fork tmux 约 6ms，启动和退出路径上逐条同步调用会叠加成可感知延迟
-- 写入改为异步，并在下一次写入前等待上一条完成，保证同一 option 的写入顺序
---@param args string[]
local function tmux_async(args)
  if tmux_job then tmux_job:wait() end

  local ok, job = pcall(vim.system, vim.list_extend({ 'tmux' }, args))
  tmux_job = ok and job or nil
end

---@param name string
---@param value string
---@return string[]
local function pane_option_args(name, value)
  return { 'set-option', '-p', '-t', vim.env.TMUX_PANE, name, value }
end

local function sync_tmux_cwd()
  tmux_async(pane_option_args('@nvim_cwd', vim.fn.getcwd()))
end

-- tmux 的 pane_current_path 只能看到 nvim 进程 cwd，看不到 :lcd / :tcd
-- 将 nvim 实际 cwd 同步到 pane option，供 tmux 层的 C-` popup 使用
function M.setup_tmux_cwd_sync()
  if tmux_cwd_sync_ready or not vim.env.TMUX_PANE then return end
  tmux_cwd_sync_ready = true
  tmux_popup_id = ('nvim-%s-%d'):format(
    vim.env.TMUX_PANE:gsub('[^%w_-]', ''),
    vim.fn.getpid()
  )

  -- 用 tmux 的 `;` 命令链一次写完三项，只 fork 一次
  local init_args = pane_option_args('@nvim_cwd', vim.fn.getcwd())
  vim.list_extend(init_args, { ';' })
  vim.list_extend(init_args, pane_option_args('@nvim_popup_id', tmux_popup_id))
  vim.list_extend(init_args, { ';' })
  vim.list_extend(init_args, pane_option_args('@nvim_pid', tostring(vim.fn.getpid())))
  tmux_async(init_args)

  local group = vim.api.nvim_create_augroup('NvimTmuxCwd', { clear = true })
  vim.api.nvim_create_autocmd('DirChanged', {
    group = group,
    callback = sync_tmux_cwd,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      if tmux_job then tmux_job:wait() end

      -- 退出前必须同步完成；合并成一次调用
      -- tmux 命令链遇到失败会中止后续命令，popup 会话常不存在，kill-session 必须放最后
      local pane = vim.env.TMUX_PANE
      vim.fn.system({
        'tmux',
        'set-option', '-p', '-u', '-t', pane, '@nvim_cwd', ';',
        'set-option', '-p', '-u', '-t', pane, '@nvim_popup_id', ';',
        'set-option', '-p', '-u', '-t', pane, '@nvim_pid', ';',
        'kill-session', '-t', '=popup-' .. tmux_popup_id,
      })
    end,
  })
end

-- toggleterm 是 opt 懒加载插件，未加载时直接 require 会失败；经 pack.loader 强制加载
-- （幂等，会跑其 setup 注册命令，不影响其余 <leader>t* 键位）
---@return table? Terminal  加载失败返回 nil
local function get_terminal_mod()
  local ok, mod = pcall(require, 'toggleterm.terminal')
  if ok then return mod end

  for _, s in ipairs(_G.Pack and _G.Pack.specs or {}) do
    if s.id == 'toggleterm' then
      require('pack.loader').load(s)
      break
    end
  end

  ok, mod = pcall(require, 'toggleterm.terminal')
  return ok and mod or nil
end

-- 终端 buffer 内键位：jk / <esc> 回 normal；normal 下 q / <esc> 隐藏本终端
-- （专用 hidden 终端不归 :ToggleTerm 编号管理，故全局 q→:ToggleTerm 对它无效，需自绑）
---@param t table  toggleterm Terminal
local function set_term_keys(t)
  local o = { buffer = t.bufnr, silent = true }
  vim.keymap.set('t', 'jk', [[<C-\><C-n>]], o)
  vim.keymap.set('t', '<esc>', [[<C-\><C-n>]], o)
  vim.keymap.set('n', 'q', function() t:close() end, o)
  vim.keymap.set('n', '<esc>', function() t:close() end, o)
end

---@param dir string
local function open_toggleterm_at(dir)
  local mod = get_terminal_mod()
  if not mod then
    vim.notify('tools.term: failed to load toggleterm', vim.log.levels.ERROR)
    return
  end

  -- 存活判断
  if not (term and term.bufnr and vim.api.nvim_buf_is_valid(term.bufnr)) then
    -- fnameescape 防 toggleterm 内部 fn.expand 把 $ / glob / 空格 当元字符
    term = mod.Terminal:new({
      dir = vim.fn.fnameescape(dir),
      direction = 'float',
      hidden = true,
      on_open = set_term_keys,
    })
    term_dir = dir
    term:open()
    return
  end

  if not term:is_open() then term:open() end

  if term_dir ~= dir then
    -- shellescape 正确处理空格 / $ 等（toggleterm 自带 change_dir 的 `cd %s` 不转义会断）
    term:send('cd ' .. vim.fn.shellescape(dir))
    term:clear()
    term_dir = dir
  end

  term:focus()
end

---@return boolean
local function in_tern_pane()
  return not vim.g.neovide
    and not (vim.env.TMUX and vim.env.TMUX ~= '')
    and vim.env.TERM_PROGRAM == 'tern'
    and (vim.env.TERN_PANE or '') ~= ''
    and #vim.api.nvim_list_uis() > 0
end

local tern_osc_seq = 0
local tern_fallback_timer ---@type uv.uv_timer_t?
local tern_focus_group = 'NvimTernPopupAck'

local function cancel_tern_fallback()
  pcall(vim.api.nvim_del_augroup_by_name, tern_focus_group)
  if tern_fallback_timer then
    pcall(function()
      tern_fallback_timer:stop()
      tern_fallback_timer:close()
    end)
    tern_fallback_timer = nil
  end
end

---经带内 OSC 2 信号通知本机或远端 Tern 客户端的 `tern-tools` 弹浮窗终端；
---若 450ms 内未收到 FocusLost（例如客户端未装 `tern-tools`），自动回退 toggleterm
---@param dir? string
---@param op 'popup_toggle'|'popup_open_at'
---@param fallback fun()
---@return boolean dispatched
local function tern_popup(dir, op, fallback)
  if not in_tern_pane() then return false end

  cancel_tern_fallback()
  tern_osc_seq = tern_osc_seq + 1
  local target_dir = dir or vim.fn.getcwd()
  local payload = ('__tern_tools:%d:%s:%s'):format(
    tern_osc_seq,
    op,
    vim.base64.encode(target_dir)
  )
  local restore = vim.fn.fnamemodify(vim.fn.getcwd(), ':t')
  if restore == '' then restore = 'nvim' end

  local group = vim.api.nvim_create_augroup(tern_focus_group, { clear = true })
  vim.api.nvim_create_autocmd('FocusLost', {
    group = group,
    once = true,
    callback = cancel_tern_fallback,
  })

  local timer = vim.uv.new_timer()
  if timer then
    tern_fallback_timer = timer
    timer:start(450, 0, vim.schedule_wrap(function()
      if tern_fallback_timer ~= timer then return end
      cancel_tern_fallback()
      fallback()
    end))
  end

  local ok = pcall(vim.api.nvim_ui_send, ('\27]2;%s\7\27]2;%s\7'):format(payload, restore))
  if not ok then
    cancel_tern_fallback()
    return false
  end
  return true
end

-- 在 dir 打开终端，优先 tmux / Tern 原生浮窗（真 tty），否则开/切换专用 toggleterm 浮动终端
-- cwd 跟随调用方（非 toggle）
--   * 未创建 → 在该目录新建浮窗终端
--   * 已存在但目录变了 → cd 到新目录（保留会话）
--   * 已存在且同目录 → 直接聚焦
---@param dir string  目标工作目录
function M.open_at(dir)
  if not dir or dir == '' then return end
  if M.popup(dir) then return end
  if tern_popup(dir, 'popup_open_at', function() open_toggleterm_at(dir) end) then
    return
  end
  open_toggleterm_at(dir)
end

-- 开一个终端：优先 tmux popup（真 tty，nvim 的终端模拟器只是兜底）
--
-- nvim 的 :terminal 是它自己实现的模拟器，重绘、鼠标、Ctrl 键都打折；
-- tmux popup 里是 tmux 原生 pane，跟平时开终端完全一致。同 leader>mp 的
-- leaf 预览走的是一条路子
--
-- 收起 popup 是 tmux 层的 C-`（见 ~/.config/tmux/conf/popup.conf）：
-- popup 打开时按键归 popup 客户端，nvim 这边收不到
---@param dir? string 工作目录，默认 nvim cwd
---@return boolean handled 是否已由 tmux 处理（false 表示调用方该走兜底）
function M.popup(dir)
  if vim.g.neovide then return false end
  if not vim.env.TMUX or vim.env.TMUX == '' then return false end

  local script = vim.env.HOME .. '/.config/tmux/scripts/popup-term.sh'
  if vim.fn.filereadable(script) == 0 then
    vim.notify('tools.term: popup script not found: ' .. script, vim.log.levels.WARN)
    return false
  end

  vim.system({
    script,
    dir or vim.fn.getcwd(),
    tmux_popup_id or '',
    vim.env.TMUX_PANE or '',
    tostring(vim.fn.getpid()),
  })
  return true
end

-- <leader>tt 入口：tmux / Tern 下用原生浮窗真终端，Neovide 等环境退回 toggleterm
function M.toggle()
  if M.popup() then return end
  if tern_popup(nil, 'popup_toggle', function() vim.cmd('ToggleTerm') end) then
    return
  end
  vim.cmd('ToggleTerm')
end

-- 在专用浮窗里跑一条一次性命令（与交互 shell 分开，保留输出便于看结果/退出码）
---@param cmd string[]  完整 argv
---@param dir? string   工作目录
---@param opts? { float_opts?: table, close_on_exit?: boolean } close_on_exit 默认 false；float_opts 透传给 toggleterm
---@return boolean opened 是否成功创建并打开终端
function M.run(cmd, dir, opts)
  if not cmd or #cmd == 0 then return false end

  local mod = get_terminal_mod()
  if not mod then
    vim.notify('tools.term: failed to load toggleterm', vim.log.levels.ERROR)
    return false
  end

  -- toggleterm 的 cmd 是 shell 字符串，逐段 shellescape 拼接，兼容空格/特殊字符
  local cmdstr = table.concat(vim.tbl_map(vim.fn.shellescape, cmd), ' ')

  if run_term then pcall(function() run_term:shutdown() end) end
  run_term = mod.Terminal:new({
    cmd = cmdstr,
    dir = dir and vim.fn.fnameescape(dir) or nil,
    direction = 'float',
    float_opts = opts and opts.float_opts or nil,
    hidden = true,
    close_on_exit = opts and opts.close_on_exit == true or false, -- 默认跑完保留输出
    on_open = set_term_keys,
  })
  run_term:open()
  local opened = run_term:is_open()
  if not opened then pcall(function() run_term:shutdown() end) end
  return opened
end

return M
