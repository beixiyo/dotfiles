-- revision hover 必须把 diff 光标位置映射到真实文件 URI，而不是向匿名 scratch 请求 LSP
local H = dofile('tests/helpers.lua')
local T, child = H.new_set({ 'VV_TEST_SYMBOLS', 'VV_ICONS' })

T['revision hover 指向 worktree 真实文档'] = function()
  child.lua_func(function()
    local source_path = vim.fn.tempname() .. '.lua'
    local source_line = 'local 名称 = true'
    vim.fn.writefile({ '-- new', source_line }, source_path)
    local resolved_source_path = assert(vim.uv.fs_realpath(source_path))

    local scratch = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { source_line })
    vim.api.nvim_win_set_buf(0, scratch)
    local byte_col = #'local 名'
    vim.api.nvim_win_set_cursor(0, { 1, byte_col })

    local request
    local original_buf_request, original_clients = vim.lsp.buf_request, vim.lsp.get_clients
    vim.lsp.get_clients = function() return { { id = 1 } } end
    vim.lsp.buf_request = function(bufnr, method, params, handler)
      request = {
        bufnr = bufnr,
        method = method,
        params = params({ offset_encoding = 'utf-16' }),
        handler = handler,
      }
      return { [1] = 10 }, function() end
    end

    require('plugins.specs.code.lsp.hover').toggle_revision({
      winid = vim.api.nvim_get_current_win(),
      source_path = source_path,
    })
    vim.lsp.buf_request, vim.lsp.get_clients = original_buf_request, original_clients

    check(request ~= nil, 'revision K 应发出 LSP hover 请求')
    check(request.method == 'textDocument/hover', 'revision K 应请求 textDocument/hover')
    check(vim.api.nvim_buf_get_name(request.bufnr) == resolved_source_path, 'LSP client 应取自真实 worktree buffer')
    check(request.params.textDocument.uri == vim.uri_from_fname(resolved_source_path), '请求 URI 应指向真实文件')
    check(request.params.position.line == 1, '应跳过工作区新增的行')
    check(request.params.position.character == vim.str_utfindex(source_line, 'utf-16', byte_col, false), '请求列应按 LSP client 的 position encoding 转换')
    request.handler(nil, nil, { bufnr = request.bufnr, client_id = 1 })
    check(vim.wait(500, function() return not vim.api.nvim_buf_is_valid(request.bufnr) end), '请求结束后应清除临时文档')
    check(vim.api.nvim_get_current_buf() == scratch, '查询不得替换快照')
  end)
end

T['revision hover 忽略空响应和单个错误，展示首份有效文档并取消剩余请求'] = function()
  child.lua_func(function()
    local file = vim.fn.tempname() .. '.ts'
    vim.fn.writefile({ 'const x = 1' }, file)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'const x = 1' })
    local shown, cancelled = {}, 0
    package.loaded['noice.lsp.hover'] = {
      on_hover = function(_, result) table.insert(shown, result.contents) end,
    }
    local original_clients, original_request = vim.lsp.get_clients, vim.lsp.buf_request
    vim.lsp.get_clients = function() return { { id = 1 }, { id = 2 }, { id = 3 }, { id = 4 } } end
    local respond
    vim.lsp.buf_request = function(buf, _, _, handler)
      respond = function(id, contents, err)
        handler(err, { contents = contents }, { bufnr = buf, client_id = id })
      end
      return { 10, 20, 30, 40 }, function() cancelled = cancelled + 1 end
    end
    local notices = _G.H.capture_notify(function()
      require('plugins.specs.code.lsp.revision').query({ winid = vim.api.nvim_get_current_win(), source_path = file }, 'hover')
      vim.lsp.get_clients, vim.lsp.buf_request = original_clients, original_request
      respond(1, { kind = 'markdown', value = ' ' })
      respond(2, nil, { message = 'unavailable' })
      respond(3, 'first')
      wait(function() return #shown == 1 end, 500, '空响应不应抢先结束 hover')
      eq(cancelled, 1, '不应等待慢客户端')
      respond(4, 'late')
      local drained = false
      vim.schedule(function() drained = true end)
      wait(function() return drained end)
    end)
    eq(shown, { 'first' }, '迟到的响应不应覆盖已经展示的文档')
    eq(notices, {}, '已有有效结果时不应报错')
  end)
end

T['revision 跳转等待支持定义查询的客户端，不被先就绪的格式化服务打断'] = function()
  child.lua_func(function()
    local api = vim.api
    local file = vim.fn.tempname() .. '.ts'
    vim.fn.writefile({ 'const x = 1' }, file)
    api.nvim_buf_set_lines(0, 0, -1, false, { 'const x = 1' })
    local original = vim.lsp.get_clients
    local clients, requests = {}, {}
    vim.lsp.get_clients = function() return clients end
    require('plugins.specs.code.lsp.revision').query({ winid = api.nvim_get_current_win(), source_path = file }, 'definition')
    local buf = vim.fn.bufnr(file)
    local function attach(method)
      local id = #clients + 1
      clients[id] = {
        id = id, offset_encoding = 'utf-16',
        supports_method = function(_, name) return name == method end,
        request = function(_, name, _, handler)
          table.insert(requests, name)
          handler(nil, {})
          return true, 1
        end,
      }
      api.nvim_exec_autocmds('LspAttach', { buffer = buf, data = { client_id = id } })
    end
    attach('textDocument/formatting')
    vim.schedule(function()
      check(api.nvim_buf_is_loaded(buf), '格式化服务就绪时仍需保留工作区文档')
      attach('textDocument/definition')
    end)
    local released = vim.wait(500, function() return not api.nvim_buf_is_valid(buf) end)
    vim.lsp.get_clients = original
    eq(requests, { 'textDocument/definition' }, '应向后就绪的语言服务发送一次定义请求')
    check(released, '查询结束后应释放临时文档')
  end)
end

return T
