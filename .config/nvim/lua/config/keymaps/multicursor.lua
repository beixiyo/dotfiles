-- VS Code 风格
--   <C-d>    选中光标下的完整单词
--   <C-S-l>  选中全文所有匹配
--   <A-LeftMouse> 添加光标
--
-- Nvim 0.13+ 原生多光标（:help multicursor）
--   Q          在当前位置添加或移除光标；可视模式下每行放一个光标
--   zq*gv      选中当前单词的所有匹配；zqgngv 选中上次搜索的所有匹配
--   q=         切换光标跟随；[C / ]C 跳到上一个 / 下一个光标
--   <Esc>      退出当前模式，保留多光标
--   <C-l>      普通模式下清除多光标；gQ 恢复清除时的光标位置
--
-- 0.12 由 vim-visual-multi 提供多光标
if not require('config.multicursor_support')() then return end

local api, fn = vim.api, vim.fn
local map = require('config.keymaps.helpers').map
local ns = api.nvim_create_namespace('nvim.multicursor')

-- 手选的 word 和自动扩选的 word 看起来一样，但只有后者要求词边界
-- 只在这一次字符可视选择中记住匹配意图，位置与选区始终由原生光标持有
local active
api.nvim_create_autocmd('ModeChanged', {
  group = api.nvim_create_augroup('config_multicursor', { clear = true }),
  pattern = 'v:*',
  callback = function() active = nil end,
})

local function target()
  if fn.mode() == 'n' then
    local row, col = unpack(api.nvim_win_get_cursor(0))
    for _, word in ipairs(fn.matchbufline('%', [[\k\+]], row, row)) do
      if word.byteidx <= col and col < word.byteidx + #word.text then
        return { text = word.text, whole = true }, { row, word.byteidx + 1 }
      end
    end
  elseif fn.mode() == 'v' then
    local anchor, cursor = fn.getpos('v'), fn.getpos('.')
    local text = table.concat(fn.getregion(anchor, cursor), '\n')
    if text == '' then return end
    local first = fn.getregionpos(anchor, cursor, { bounds = true, eol = true })[1][1]
    local query = active and active.text == text and active or { text = text }
    return query, { first[2], first[3] }
  end
end

local function search_pattern(query)
  local literal = fn.escape(query.text, '\\'):gsub('\n', '\\n')
  if query.whole then literal = [[\<]] .. literal .. [[\>]] end
  return [[\V\C]] .. literal
end

local function has_cursor(row, col)
  local pos = { row - 1, col - 1 }
  return #api.nvim_buf_get_extmarks(0, ns, pos, pos, { limit = 1 }) > 0
end

local function next_match(pattern, start, continuing)
  return fn.searchpos(pattern, 'nw', 0, 0, function()
    local row, col = fn.line('.'), fn.col('.')
    return (row == start[1] and col == start[2]) or (continuing and has_cursor(row, col))
  end)
end

-- zqgn 用搜索匹配为每个光标设置独立的 gv 范围。前置 v 把落点限制到当前一处，
-- 不限制匹配本身的长度，跨行和组合字符都不需要自己算移动步数
local function place(pos, all)
  api.nvim_win_set_cursor(0, { pos[1], pos[2] - 1 })
  vim.cmd.normal({ args = { all and 'zqgn' or 'vzqgn' }, bang = true })
end

local function select_matches(all)
  local query, start = target()
  if not query then return end

  local visual = fn.mode() == 'v'
  local pattern = search_pattern(query)
  local continuing = not all and query == active and has_cursor(unpack(start))
  local next_pos = (visual or all) and next_match(pattern, start, continuing)
  -- 选满后不能退出再重建选区，否则之前的可视动作可能再次作用于已有光标
  if visual and next_pos[1] == 0 then return end

  if not continuing then api.nvim_buf_clear_namespace(0, ns, 0, -1) end
  if not visual and (not all or next_pos[1] == 0) then
    -- 只选当前词不应创建重合副光标，否则 Esc 后移到别处编辑仍会改到这里
    active = query
    api.nvim_feedkeys('viw', 'in', false)
    return
  end
  if visual then vim.cmd.normal({ args = { '\27' }, bang = true }) end

  local previous, direction, highlight = fn.getreg('/'), vim.v.searchforward, vim.v.hlsearch
  local wrap = vim.o.wrapscan
  local ok, err = pcall(function()
    if not wrap then vim.o.wrapscan = true end
    fn.setreg('/', pattern)
    if not continuing then place(start, all) end
    if not all then place(next_pos, false) end
  end)
  if not wrap then vim.o.wrapscan = false end
  fn.setreg('/', previous)
  vim.v.searchforward, vim.v.hlsearch = direction, highlight
  if not ok then error(err) end

  active = query
  -- gv 必须作为下一条输入交给原生重放；在当前映射里 :normal! gv 只会选中主光标
  api.nvim_feedkeys('gv', 'in', false)
end

local function extend_vertical(delta)
  local row = fn.line('.')
  local marks = api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
  for _, mark in ipairs(marks) do
    local other = mark[2] + 1
    if (other - row) * delta > 0 then row = other end
  end
  row = row + delta
  if row < 1 or row > api.nvim_buf_line_count(0) then return end

  local col = fn.virtcol2col(0, row, fn.virtcol('.', true)[1])
  api.nvim_buf_set_extmark(0, ns, row - 1, math.max(0, col - 1), {})
  if #marks == 0 then vim.bo.follow = true end
end

map({ 'n', 'x' }, '<C-d>', function() select_matches(false) end, { desc = 'Multicursor: select next match' })
map({ 'n', 'x' }, '<C-S-l>', function() select_matches(true) end, { desc = 'Multicursor: select all matches' })
map('n', '<C-Up>', function() extend_vertical(-1) end, { desc = 'Multicursor: add cursor above' })
map('n', '<C-Down>', function() extend_vertical(1) end, { desc = 'Multicursor: add cursor below' })
-- 非递归映射直达原生命令，Ctrl+左键本身仍由 vv-symbols 处理定义跳转
map('n', '<A-LeftMouse>', '<C-LeftMouse>', { desc = 'Multicursor: toggle cursor at mouse' })
