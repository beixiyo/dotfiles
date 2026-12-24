-- ================================
-- 用户命令（:Foo 形式）集中注册
-- 与 keymaps（按键映射）/ autocmd（事件触发）职责分离
-- ================================

-- sudo 补刀：:W → 提权写入
-- Neovim 的 :w !cmd 走 pipe 无 PTY（neovim/neovim#1716），密码提示不出来
-- 解法：inputsecret() 取密码 → sudo -S（从 stdin 读密码）→ cp tempfile target
local function sudo_write()
  local path = vim.fn.expand('%:p')
  if path == '' then
    vim.notify('W: 文件名为空', vim.log.levels.ERROR)
    return
  end

  local tmp = vim.fn.tempname()
  local ok, err = pcall(vim.cmd, 'write! ' .. vim.fn.fnameescape(tmp))
  if not ok then
    vim.fn.delete(tmp)
    vim.notify('W: 写临时文件失败：' .. tostring(err), vim.log.levels.ERROR)
    return
  end

  local password = vim.fn.inputsecret('[sudo] password: ')
  vim.cmd('redraw')

  -- sudo -S 从 stdin 读密码；cp 不读 stdin，两者无干扰
  vim.fn.system(
    string.format('sudo -S cp %s %s', vim.fn.shellescape(tmp), vim.fn.shellescape(path)),
    password .. '\n'
  )
  vim.fn.delete(tmp)

  if vim.v.shell_error == 0 then
    vim.bo.modified = false
  else
    vim.notify('W: sudo 写入失败', vim.log.levels.ERROR)
  end
end

vim.api.nvim_create_user_command('W', sudo_write, { desc = 'sudo 写入当前文件' })


-- =======================
-- CopyPathLine：复制当前文件绝对路径 + 行号（与 lualine 行号段点击效果一致）
-- normal: path:42  /  visual (`:'<,'>CopyPathLine`): path:42-51
-- =======================
vim.api.nvim_create_user_command("CopyPathLine", function(opts)
  local line_arg
  if opts.range == 2 then
    line_arg = { opts.line1, opts.line2 }
  elseif opts.range == 1 then
    line_arg = { opts.line1, opts.line1 }
  else
    line_arg = true
  end

  local editor = require("vv-utils.editor")
  local p = editor.build_path({ line = line_arg })
  if not p and vim.b.vv_git_source_path then
    p = editor.build_path({
      path = vim.b.vv_git_source_path,
      line = line_arg,
    })
  end
  if not p then
    return vim.notify("CopyPathLine: current buffer has no file path", vim.log.levels.WARN)
  end

  local diags = vim.diagnostic.get(0, { lnum = vim.fn.line('.') - 1 })
  if #diags > 0 then
    vim.cmd('redraw')
    if vim.fn.confirm('Include diagnostics?', '&Yes\n&No', 2) == 1 then
      local labels = { 'Error', 'Warn', 'Info', 'Hint' }
      for _, d in ipairs(diags) do
        p = p .. '\n' .. (labels[d.severity] or 'Unknown') .. ': ' .. d.message
      end
    end
  end

  editor.copy(p, { title = 'CopyPath', silent = true })
end, { range = true, desc = "复制当前文件路径 + 行号" })


-- LspInfo：当前 buffer 的 LSP 客户端信息
vim.api.nvim_create_user_command('LspInfo', function()
  require('config.lsp_info').open()
end, { desc = 'Show LSP clients for the current buffer' })

-- VVImagePreview：把当前编辑的 SVG（含未保存修改）或光标下的图片路径/URL 弹出 90% 矢量高清浮窗查看
vim.api.nvim_create_user_command('VVImagePreview', function(o)
  require('tools.image-preview').open({ src = o.args ~= '' and o.args or nil })
end, {
  nargs = '?',
  complete = 'file',
  desc = 'Preview SVG buffer or image under cursor in 90% zoom modal',
})
