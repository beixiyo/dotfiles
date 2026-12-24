-- LSP hover 的显示与关闭策略
local api = vim.api
local M = {}

---noice 的 hover 由内容窗口和不可聚焦的边框窗口组成，必须经 noice 自己隐藏才能一并收掉
---@return boolean closed
function M.close()
  local ok_docs, docs = pcall(require, 'noice.lsp.docs')
  if ok_docs and docs._messages then
    local msg = docs._messages.hover
    if msg and msg.win and msg:win() then
      docs.hide(msg)
      return true
    end
  end

  for _, win in ipairs(api.nvim_list_wins()) do
    local ok, marker = pcall(api.nvim_win_get_var, win, 'textDocument/hover')
    if ok and marker then
      pcall(api.nvim_win_close, win, true)
      return true
    end
  end
  return false
end

function M.toggle()
  if not M.close() then vim.lsp.buf.hover({ silent = true }) end
end

function M.toggle_revision(context)
  if not M.close() then require('plugins.specs.code.lsp.revision').query(context, 'hover') end
end

return M
