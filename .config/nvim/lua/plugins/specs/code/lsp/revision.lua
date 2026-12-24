-- revision 是匿名只读快照。只在查询期间借用工作区文档，绝不把快照发给 LSP
local api = vim.api
local M = {}
local pending
local borrowed = {}
local timeout_ms = 5000

local function warn(message)
  vim.notify('Revision LSP: ' .. message, vim.log.levels.WARN)
end

-- 只接受未变化的行。插入 hunk 的起点是前一行，删除/替换的起点是第一条受影响的行
local function mapped_row(snapshot, source, row)
  local function lines(buf) return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n') .. '\n' end
  local delta = 0
  for _, hunk in ipairs(vim.text.diff(lines(snapshot), lines(source), { result_type = 'indices' })) do
    local start, removed, added = hunk[1], hunk[2], hunk[4]
    if start > row or (removed == 0 and start == row) then break end
    if row < start + removed then return end
    delta = delta + added - removed
  end
  return row + delta
end

-- 只释放此次加载且没有被用户接管的文档。原本存在的 unloaded buffer 保留身份
local function borrow(file)
  local existed = vim.fn.bufexists(file) == 1
  local buf = vim.fn.bufadd(file)
  local previous = borrowed[buf]
  if not previous and api.nvim_buf_is_loaded(buf) then return buf, function() end end

  -- 连按时下一次请求可能先于上一次的延迟释放接管同一文档
  local lease = previous and vim.deepcopy(previous) or { existed = existed, listed = vim.bo[buf].buflisted }
  borrowed[buf] = lease
  local function release()
    vim.schedule(function()
      if borrowed[buf] ~= lease then return end
      borrowed[buf] = nil
      if not api.nvim_buf_is_valid(buf) or vim.bo[buf].modified or #vim.fn.win_findbuf(buf) > 0 then return end
      if not lease.listed and vim.bo[buf].buflisted then return end
      api.nvim_buf_delete(buf, { unload = lease.existed })
    end)
  end
  if not pcall(vim.fn.bufload, buf) or not api.nvim_buf_is_loaded(buf) then
    release()
    return nil
  end
  return buf, release
end

local function before_jump()
  local git = require('vv-git')
  if git.is_open() then git.close() end
  return not git.is_open()
end

-- Hover 既可以是字符串、带 value 的对象，也可以是 MarkedString 列表
local function has_text(contents)
  if type(contents) == 'string' then return contents:find('%S') ~= nil end
  if type(contents) ~= 'table' then return false end
  if contents.value then return has_text(contents.value) end
  for _, item in ipairs(contents) do
    if has_text(item) then return true end
  end
  return false
end

local function hover(buf, cursor, finish)
  local method = 'textDocument/hover'
  if #vim.lsp.get_clients({ bufnr = buf, method = method }) == 0 then return end
  local line = api.nvim_buf_get_lines(buf, cursor.line, cursor.line + 1, false)[1]
  local requests, cancel, failure
  requests, cancel = vim.lsp.buf_request(buf, method, function(client)
    return {
      textDocument = vim.lsp.util.make_text_document_params(buf),
      position = {
        line = cursor.line,
        character = vim.str_utfindex(line, client.offset_encoding, cursor.byte_col, false),
      },
    }
  end, vim.schedule_wrap(function(err, result, ctx)
    -- 只统计实际发出的请求；即使客户端同步响应，也等 buf_request 返回后再结算
    if not requests[ctx.client_id] then return end
    requests[ctx.client_id] = nil
    if err or not has_text(result and result.contents) then
      failure = failure or err
      if not next(requests) and finish() then warn(failure and failure.message or 'No hover information') end
      return
    end
    if not finish() then return end
    if next(requests) then cancel() end
    local ok, noice = pcall(require, 'noice.lsp.hover')
    if ok then return noice.on_hover(nil, result, ctx) end
    local markdown = vim.lsp.util.convert_input_to_markdown_lines(result.contents)
    vim.lsp.util.open_floating_preview(markdown, 'markdown', { focus_id = 'textDocument/hover' })
  end))
  if not next(requests) and finish() then warn('Cannot start hover request') end
  return cancel
end

function M.query(context, method)
  if pending then pending() end
  local win, file = context.winid, context.source_path
  if not api.nvim_win_is_valid(win) or not file or vim.fn.filereadable(file) ~= 1 then
    return warn('Working tree file unavailable')
  end
  local snapshot, pos = api.nvim_win_get_buf(win), api.nvim_win_get_cursor(win)
  local buf, release = borrow(file)
  if not buf then return warn('Cannot load working tree file') end
  local row = mapped_row(snapshot, buf, pos[1])
  if not row then
    release()
    return warn('This line differs in the working tree')
  end
  local cursor = { line = row - 1, byte_col = pos[2] }
  local timer, subscription, attach, cancel
  local function finish()
    if pending ~= cancel then return false end
    pending = nil
    if timer and not timer:is_closing() then timer:close() end
    api.nvim_del_autocmd(subscription)
    if attach then api.nvim_del_autocmd(attach) end
    release()
    return true
  end

  local stop_request
  cancel = function()
    if finish() and stop_request then stop_request() end
  end

  pending = cancel
  subscription = api.nvim_create_autocmd({ 'BufLeave', 'BufWipeout', 'WinLeave', 'CursorMoved' }, {
    buffer = snapshot,
    callback = cancel,
  })

  if method ~= 'hover' then
    stop_request = require('vv-symbols').peek({
      buf = buf, cursor = cursor, method = method, on_finish = finish, before_jump = before_jump,
    })
    if not stop_request then finish() end
    return
  end

  timer = vim.defer_fn(function()
    if pending ~= cancel then return end
    cancel()
    warn('Language server did not respond in time')
  end, timeout_ms)
  local tick = api.nvim_buf_get_changedtick(buf)
  local function request_hover()
    if pending ~= cancel or stop_request then return end
    if not api.nvim_buf_is_loaded(buf) or api.nvim_buf_get_changedtick(buf) ~= tick then return cancel() end
    stop_request = hover(buf, cursor, finish)
    if stop_request and attach then api.nvim_del_autocmd(attach); attach = nil end
  end
  request_hover()
  if not stop_request and pending == cancel then
    attach = api.nvim_create_autocmd('LspAttach', { buffer = buf, callback = vim.schedule_wrap(request_hover) })
  end
end

return M
