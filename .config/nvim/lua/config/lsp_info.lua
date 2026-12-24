-- 当前 buffer 的 LSP 信息；进程内存只采样服务端主进程，不包含子进程
local Process = require('vv-utils.process')

local M = {}

local capabilities = {
  { 'textDocument/completion', 'completion' },
  { 'textDocument/hover', 'hover' },
  { 'textDocument/definition', 'definition' },
  { 'textDocument/references', 'references' },
  { 'textDocument/rename', 'rename' },
  { 'textDocument/codeAction', 'codeAction' },
  { 'textDocument/formatting', 'format' },
  { 'textDocument/signatureHelp', 'signature' },
  { 'textDocument/codeLens', 'codeLens' },
  { 'textDocument/semanticTokens', 'semanticTokens' },
  { 'textDocument/inlayHint', 'inlayHint' },
}

local function extract_pid(transport)
  local process = type(transport) == 'table' and transport.sysobj
  local pid = process and process.pid

  if type(pid) == 'number' and pid > 0 and type(process.is_closing) == 'function' then
    local ok, closing = pcall(process.is_closing, process)
    if ok and not closing then return pid end
  end
end

-- Neovim 公共 RPC 接口不暴露 PID：0.13+ 直接挂在 rpc.transport，0.12 需从 is_closing 的 upvalue 提取
local function local_pid(client)
  local rpc = client.rpc
  if type(rpc) ~= 'table' then return nil end

  local direct = extract_pid(rpc.transport)
  if direct then return direct end
  if type(rpc.is_closing) ~= 'function' then return nil end

  for index = 1, 20 do
    local name, value = debug.getupvalue(rpc.is_closing, index)
    if not name then break end

    if type(value) == 'table' then
      local pid = extract_pid(value.transport)
      if pid then return pid end
    end
  end
end

local function parse_ps_rss(stdout)
  local rss_by_pid = {}

  for line in (stdout or ''):gmatch('[^\r\n]+') do
    local pid_str, rss_str = vim.trim(line):match('^(%d+)%s+(%d+)$')
    local pid, rss = tonumber(pid_str), tonumber(rss_str)
    if pid and rss then rss_by_pid[pid] = rss end
  end

  return rss_by_pid
end

local function field(label, value)
  return { chunks = { { label .. '  ', 'Comment' }, { value or '—', 'Normal' } } }
end

function M.open()
  local bufnr = vim.api.nvim_get_current_buf()
  local clients = vim.lsp.get_clients({ bufnr = bufnr })
  local filetype = vim.bo[bufnr].filetype

  local order = {}
  local memory = {}
  local rss_kib = {}
  local pid_by_client = {}
  local pids = {}
  local seen_pids = {}

  local os_name = vim.uv.os_uname().sysname
  local can_sample = (os_name == 'Darwin' or os_name == 'Linux') and vim.fn.executable('ps') == 1

  for index, client in ipairs(clients) do
    order[client.id] = index

    if can_sample then
      local pid = local_pid(client)
      if pid then
        pid_by_client[client.id] = pid
        memory[client.id] = 'Loading main process RSS…'

        if not seen_pids[pid] then
          seen_pids[pid] = true
          pids[#pids + 1] = tostring(pid)
        end
      end
    end
  end

  local cancel_ps
  local view = require('vv-utils.ui_view').open({
    title = 'LspInfo',
    filetype = 'lsp-info',
    desc_prefix = 'lsp-info',
    width = 0.5,
    height = 'content',
    expand_key = false,
    section_keys = false,
    on_close = function()
      if cancel_ps then cancel_ps() end
    end,
    page = function()
      local sorted = vim.list_slice(clients)
      table.sort(sorted, function(a, b)
        local ra, rb = rss_kib[a.id], rss_kib[b.id]
        if ra ~= rb then
          if ra == nil then return false end
          if rb == nil then return true end
          return ra > rb
        end
        return order[a.id] < order[b.id]
      end)

      local header = { field('Filetype', filetype ~= '' and filetype or '—') }

      for _, client in ipairs(sorted) do
        local version = client.server_info and client.server_info.version
        header[#header + 1] = ''
        header[#header + 1] = { chunks = { { client.name, 'Title' }, { version and ('  v' .. version) or '', 'Comment' } } }

        local cmd = client.config.cmd
        local command = type(cmd) == 'table' and table.concat(cmd, ' ')
          or type(cmd) == 'function' and '<function>' or tostring(cmd or '—')

        header[#header + 1] = field('Command', command)
        header[#header + 1] = field('Root', client.root_dir or client.config.root_dir or '—')

        local filetypes = client.config.filetypes or {}

        header[#header + 1] = field('Filetypes', #filetypes > 0 and table.concat(filetypes, ', ') or '—')
        header[#header + 1] = field('Client ID', tostring(client.id))
        header[#header + 1] = field('Memory', memory[client.id] or 'Unavailable (main process RSS)')
        header[#header + 1] = field('Capabilities', '')

        for start = 1, #capabilities, 3 do
          local chunks = {}

          for index = start, math.min(start + 2, #capabilities) do
            local cap = capabilities[index]
            local ok, supported = pcall(client.supports_method, client, cap[1], bufnr)
            supported = ok and supported
            chunks[#chunks + 1] = { (supported and '● ' or '○ ') .. cap[2] .. '  ', supported and 'String' or 'Comment' }
          end

          header[#header + 1] = { chunks = chunks }
        end
      end
      return { header = header, sections = {}, empty = #clients == 0 and 'No active clients' or nil }
    end,
  })

  if #pids == 0 or not view.is_open() then return end

  cancel_ps = Process.start({ 'ps', '-o', 'pid=,rss=', '-p', table.concat(pids, ',') }, { text = true }, function(result)
    if not view.is_open() then return end

    local rss_by_pid = parse_ps_rss(result.stdout)
    for id, pid in pairs(pid_by_client) do
      local rss = rss_by_pid[pid]
      rss_kib[id] = rss
      memory[id] = rss and ('%.1f MiB (main process RSS)'):format(rss / 1024)
        or 'Unavailable (main process RSS)'
    end

    view.refresh()
  end)
end

return M
