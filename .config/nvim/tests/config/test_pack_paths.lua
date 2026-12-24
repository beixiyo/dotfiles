-- 验证启动阶段不依赖尚未挂载的 vv-utils，也不调用真实的 vim.pack.del
local H = dofile('tests/helpers.lua')
local T, child = H.new_set()

T['反斜杠扫描与正斜杠扫描一致，空扫描不能作为清理依据'] = function()
  child.lua_func(function()
    local base = vim.fn.stdpath('config') .. '/lua/plugins/specs/'
    vim.fn.mkdir(base .. 'tools/demo', 'p')
    vim.fn.writefile({ "return { name = 'file' }" }, base .. 'tools/demo.lua')
    vim.fn.writefile({ "return { name = 'directory' }" }, base .. 'tools/demo/init.lua')
    vim.fn.writefile({ "return { name = 'other' }" }, base .. 'tools/other.lua')

    local scan = require('pack.scan')
    local normal, errors = scan.collect()
    check(not errors and #normal == 2 and normal[1].name == 'directory', '同名目录 spec 应优先')
    local glob = vim.fn.glob
    vim.fn.glob = function(...)
      return vim.tbl_map(function(file) return (file:gsub('/', '\\')) end, glob(...))
    end
    local native, native_errors = scan.collect()
    check(not native_errors, 'Windows 分隔符不应产生加载错误')
    eq(native, normal, 'Windows 路径不能丢失任何 spec')
    vim.fn.glob = function() return {} end
    local empty, incomplete = scan.collect()
    vim.fn.glob = glob
    check(#empty == 0 and incomplete, '空扫描必须标记为不完整')
    eq(require('pack.spec').resolve_name({ dir = [[C:\plugins\demo.nvim\]] }), 'demo.nvim', '本地目录应取末段')
  end)
end

T['孤儿清理只传插件名，并跳过空保护集合'] = function()
  child.lua_func(function()
    local pack = vim.fn.stdpath('data') .. '/site/pack/core/opt'
    vim.fn.mkdir(pack .. '/active.nvim', 'p')
    vim.fn.mkdir(pack .. '/unused.nvim', 'p')
    local expand = vim.fn.expand
    vim.fn.expand = function(pattern, ...)
      local values = expand(pattern, ...)
      if pattern == pack .. '/*' then
        return vim.tbl_map(function(dir) return (dir:gsub('/', '\\')) end, values)
      end
      return values
    end
    local sync = require('pack.sync').sync
    local deletions = {}
    vim.pack.del = function(names) table.insert(deletions, names) end
    _G.H.capture_notify(function()
      sync({}, {}, {})
      sync({ 'owner/active.nvim' }, {}, {})
      local done = false
      vim.schedule(function() done = true end)
      wait(function() return done end, 1000, '清理回调没有结束')
    end)
    vim.fn.expand = expand
    eq(deletions, { { 'unused.nvim' } }, '只能删除已确认的孤儿插件')
  end)
end

return T
