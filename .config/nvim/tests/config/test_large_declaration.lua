local H = dofile(vim.env.VV_TEST_REPO .. '/tests/helpers.lua')
local T, child = H.new_set()

T['大声明只放行基础高亮，不把压缩文件、超大生成物或其他大文件误当成类型库'] = function()
  child.lua_func(function()
    local api = vim.api
    local policy = require('plugins.specs.code.treesitter.file_policy')
    local function mode(name, lines, ft)
      local buf = api.nvim_create_buf(false, false)
      api.nvim_buf_set_name(buf, assert(vim.env.VV_TEST_TMP) .. '/' .. name)
      api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].filetype = ft
      return policy.mode(buf)
    end

    local formatted = {}
    for i = 1, 40000 do formatted[i] = 'declare const Member' .. i .. ': number;' end

    assert(mode('medium.d.ts', formatted, 'typescript') == 'basic', '普通 ft 的大型声明也应只挂基础高亮')
    assert(mode('sdk.d.ts', formatted, 'bigfile') == 'basic', 'bigfile 身份不能挡住正常排版声明的基础色')
    assert(not mode('sdk.ts', formatted, 'bigfile'), '不放开其他扩展名')
    assert(not mode('min.d.ts', { string.rep('x', 130000) }, 'bigfile'), '长行文件不得启动 parser')
    assert(not mode('huge.d.ts', vim.fn['repeat']({ string.rep('x', 500) }, 8500), 'bigfile'), '正常行宽也不能绕过字节硬上限')
    assert(mode('small.d.ts', { 'interface A {}' }, 'typescript') == 'normal', '小文件保留原有能力')
  end)
end

T['Tree-sitter 和彩虹共用行形状保护，包括尚未标记 bigfile 的缓存和快照'] = function()
  child.lua_func(function()
    local api = vim.api
    local bigfile = require('vv-utils.bigfile')
    local policy = require('plugins.specs.code.treesitter.file_policy')
    local rainbow = require('plugins.specs.ui.vv-rainbow').opts.condition
    bigfile.setup({ notify = false, soft_size = 120, size = 240, extended_size = 360, line_length = 120 })

    local buf = api.nvim_create_buf(false, false)
    api.nvim_buf_set_name(buf, assert(vim.env.VV_TEST_TMP) .. '/sdk.d.ts')
    vim.bo[buf].filetype = 'typescript'
    assert(policy.mode(buf) == 'normal' and rainbow(buf), '正常文件应保留高亮与彩虹')
    api.nvim_buf_set_lines(buf, 0, -1, false, { string.rep('x', 200) })
    assert(not policy.mode(buf) and not rainbow(buf), '小文件的长行也必须保护，不依赖 ft 标记')

    -- 每行含换行正好 30 字节，用实际 buffer 验证三个边界（等于上限仍放行）
    local function set_rows(n)
      api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn['repeat']({ 'declare const member: string;' }, n))
    end
    set_rows(4)
    assert(policy.mode(buf) == 'normal' and rainbow(buf), '软阈值以内（含边界）的声明应走普通流程')
    set_rows(8)
    assert(policy.mode(buf) == 'no_indent' and rainbow(buf), '硬阈值以内的声明只降缩进，保留彩虹')
    set_rows(12)
    assert(policy.mode(buf) == 'basic' and not rainbow(buf), '仅超字节硬阈值，声明可放行到扩展上限')
    api.nvim_buf_set_name(buf, assert(vim.env.VV_TEST_TMP) .. '/app.ts')
    assert(not policy.mode(buf) and not rainbow(buf), '相同字节数的普通文件不能使用声明豁免')
    set_rows(8)
    assert(policy.mode(buf) == 'no_indent' and rainbow(buf), '中档普通源码也应保留高亮与彩虹')
    api.nvim_buf_set_name(buf, assert(vim.env.VV_TEST_TMP) .. '/sdk.d.ts')
    set_rows(13)
    assert(not policy.mode(buf), '超过自定义扩展上限，声明也不可着色')
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn['repeat']({ string.rep('x', 200) }, 650))
    assert(not policy.mode(buf), '大型声明也要尊重已配置的行长阈值')

    local snapshot = api.nvim_create_buf(false, true)
    vim.bo[snapshot].filetype = 'typescript'
    api.nvim_buf_set_lines(snapshot, 0, -1, false, { string.rep('x', 200) })
    assert(not rainbow(snapshot), '无名快照不能绕过彩虹的资源保护')
  end)
end

return T
