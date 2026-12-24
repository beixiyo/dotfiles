local h = require("config.keymaps.helpers")
local map = h.map

require('tools.term').setup_tmux_cwd_sync()

local severity_labels = { 'Error', 'Warn', 'Info', 'Hint' }

local function panel_node_path()
  local ft = vim.bo.filetype
  if ft == 'vv-explorer' then
    local paths = require('vv-explorer').get_target_paths()
    return #paths > 0 and table.concat(paths, '\n') or nil
  elseif ft == 'vv-git-panel' or vim.b.vv_git_scratch then
    local paths = require('vv-git').get_target_paths()
    return #paths > 0 and table.concat(paths, '\n') or nil
  end
end

local function resolve_send_target()
  local home = vim.env.HOME
  local specs = {
    {
      match = vim.env.TMUX ~= nil,
      script = home .. '/.config/tmux/scripts/send-to-pane.sh',
      warn = 'No target tmux pane found',
      no_ai_warn = 'No foreground AI CLI found in this tmux window; nothing sent',
    },
    {
      match = vim.env.TERM_PROGRAM == 'tern',
      bun = true,
      script = home .. '/.config/tern/scripts/send-to-pane.ts',
      warn = 'No target tern pane found',
      no_ai_warn = 'No foreground AI CLI found in this tern tab; nothing sent',
    },
    {
      match = vim.env.KITTY_WINDOW_ID ~= nil or vim.env.NVD_KITTY_TARGET_WINDOW ~= nil,
      bun = true,
      script = home .. '/.config/kitty/scripts/send-to-window.ts',
      warn = 'No target kitty window found (open a non-vim split/tab first)',
    },
    {
      match = vim.env.WEZTERM_PANE ~= nil,
      bun = true,
      script = home .. '/.config/wezterm/scripts/send-to-pane.ts',
      warn = 'No target wezterm pane found (open a non-vim split first)',
    },
  }

  for _, spec in ipairs(specs) do
    if spec.match then return spec end
  end
end

local function send_path_to_pane(is_visual)
  return function()
    local target = resolve_send_target()

    local base_text, diags
    local node_path = panel_node_path()
    if node_path then
      base_text = node_path
      diags     = {}
    else
      local p = vim.fn.expand('%:p')
      if p == '' then
        return vim.notify("Send path: current buffer has no file path", vim.log.levels.WARN)
      end
      p = require('vv-utils.path').norm(p)

      if is_visual then
        local l1 = vim.fn.line("v")
        local l2 = vim.fn.line(".")
        if l1 > l2 then l1, l2 = l2, l1 end
        p = l1 == l2 and string.format('%s:%d', p, l1) or string.format('%s:%d-%d', p, l1, l2)
      else
        p = p .. ':' .. vim.api.nvim_win_get_cursor(0)[1]
      end

      base_text = p
      diags     = vim.diagnostic.get(0, { lnum = vim.fn.line('.') - 1 })
    end

    if not target then
      local clip = base_text
      if #diags > 0 then
        vim.cmd('redraw')
        if vim.fn.confirm('Include diagnostics?', '&Yes\n&No', 2) == 1 then
          for _, d in ipairs(diags) do
            clip = clip .. '\n' .. (severity_labels[d.severity] or 'Unknown') .. ': ' .. d.message
          end
        end
      end
      return require('vv-utils.editor').copy(clip, { title = 'CopyPath', silent = true })
    end

    local text = base_text
    for _, d in ipairs(diags) do
      text = text .. '\n' .. (severity_labels[d.severity] or 'Unknown') .. ': ' .. d.message
    end

    if target.bun and vim.fn.executable('bun') == 0 then
      return vim.notify("bun is required but not found in PATH", vim.log.levels.ERROR)
    end
    if vim.fn.filereadable(target.script) == 0 then
      return vim.notify("Script not found: " .. target.script, vim.log.levels.ERROR)
    end

    local cmd = target.bun and { 'bun', 'run', target.script } or target.script
    vim.fn.system(cmd, ' ' .. text .. ' ')
    if target.no_ai_warn and vim.v.shell_error == 2 then
      vim.notify(target.no_ai_warn, vim.log.levels.WARN)
    elseif vim.v.shell_error ~= 0 then
      vim.notify(target.warn, vim.log.levels.WARN)
    end
  end
end

map("n", "<leader>ts", send_path_to_pane(false), { desc = "Send path" })
map("x", "<leader>ts", send_path_to_pane(true), { desc = "Send range" })

-- 终端：tmux / Tern 下弹原生浮窗终端（真 tty），否则退回 toggleterm
-- 放这里而不是 toggleterm 的 spec.keys，是为了让 tmux / Tern 路径不必加载该插件
map({ "n", "t" }, "<leader>tt", function()
  require("tools.term").toggle()
end, { desc = "Toggle term" })
