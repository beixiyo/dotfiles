local Window = require('vv-utils.ui_window')
local api = vim.api
local M = {}

local function attach(group)
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local keys = require('fff.conf').get().keymaps
  local hints = {
    { key = '<M-p>', desc = 'Filter' }, { key = 'g?', desc = 'Help' },
    { key = { '<C-n>', '<C-p>' }, desc = 'Move' }, { key = keys.send_to_quickfix, desc = 'Quickfix' },
    { key = { keys.cycle_previous_query, keys.cycle_forward_query }, desc = 'History' },
    { key = keys.select_vsplit, desc = 'VSplit' }, { key = keys.select_split, desc = 'Split' },
  }
  local function footer()
    if not api.nvim_win_is_valid(win) then return end
    local chunks = Window.key_hints(hints, { max_width = api.nvim_win_get_width(win) })
    api.nvim_win_set_config(win, { footer = chunks or '', footer_pos = 'left' })
  end
  footer()
  local resize = api.nvim_create_autocmd('VimResized', { group = group, callback = vim.schedule_wrap(footer) })

  -- fff 失焦会关闭整个 picker，帮助只能在输入框上方展示，不接管焦点
  local help
  vim.keymap.set('n', 'g?', function()
    if help and api.nvim_win_is_valid(help.win) then help.close(); return end
    local rows = vim.list_extend(vim.list_slice(hints, 4), {
      { key = keys.select_tab, desc = 'Open in new tab' },
      { key = keys.move_down, desc = 'Next result' }, { key = keys.move_up, desc = 'Previous result' },
      { key = keys.preview_scroll_down, desc = 'Scroll preview down' },
      { key = keys.preview_scroll_up, desc = 'Scroll preview up' },
      { key = 'q', desc = 'Close (Normal)' },
    })
    table.insert(rows, 1, hints[1])
    if require('fff.picker_ui.picker_ui_state').state.mode == 'grep' then
      table.insert(rows, { key = keys.cycle_grep_modes, desc = 'Search mode' })
      table.insert(rows, { key = keys.grep_jump_to_next_file, desc = 'Next file' })
      table.insert(rows, { key = keys.grep_jump_to_prev_file, desc = 'Previous file' })
    end
    local scratch = api.nvim_create_buf(false, true)
    vim.bo[scratch].bufhidden = 'wipe'
    local ns = api.nvim_create_namespace('FFFHelp')
    for i, hint in ipairs(rows) do
      require('vv-utils.ui_rows').set_line(scratch, ns, i - 1, { chunks = Window.key_hints({ hint }) })
    end
    help = Window.open_float(scratch, { enter = false, width = 40, height = #rows, zindex = 200, title = ' g? · Close help ' })
    api.nvim_win_set_config(help.win, { focusable = false, mouse = false })
  end, { buffer = buf, desc = 'Toggle search help' })
  api.nvim_create_autocmd('User', { group = group, pattern = 'FFFClose', once = true, callback = function()
    api.nvim_del_autocmd(resize)
    if help then help.close() end
  end })
end

function M.setup()
  local group = api.nvim_create_augroup('FFFUI', { clear = true })
  api.nvim_create_autocmd('User', { group = group, pattern = 'FFFOpen', callback = function() attach(group) end })
  -- fff 可能先于主题加载，直接引用标准高亮组，换色时自动跟随主题
  return {
    grep_plain_active = 'Title', grep_regex_active = 'Number',
    grep_fuzzy_active = 'PreProc', grep_definition_active = 'String',
  }
end

return M
