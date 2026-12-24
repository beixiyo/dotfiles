local T, child = dofile('tests/helpers.lua').new_set({
  'VV_ICONS', 'VV_TEST_RENDER_MD', 'VV_TEST_MD_PARSERS',
})

T['Markdown 图片按显式标签、首个定义和完整 HTML 属性解析'] = function()
  child.lua_func(function()
    local api = vim.api
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_name(buf, vim.env.VV_TEST_TMP .. '/README.md')
    vim.bo[buf].filetype = 'markdown'
    local lines = {
      '![ok][logo] ![logo][] ![logo] ![logo][missing]',
      '',
      '[logo]: first.png',
      '[logo]: ignored.png',
      '',
      '<img data-src="other.png" alt=" src=wrong" Src="actual.png" width=50>',
      '',
      '![escaped](./sample\\(1\\).png)',
    }
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local parser = require('plugins.specs.code.render-markdown.parser')
    local found = {}
    for _, item in ipairs(parser.collect_items(buf, 0, #lines - 1)) do
      found[#found + 1] = vim.fs.basename(item.src)
      if item.row == 5 then eq(item.width_px, 50) end
    end
    table.sort(found)
    eq(found, { 'actual.png', 'first.png', 'first.png', 'first.png', 'sample(1).png' })
  end)
end

T['源码中的内联 SVG 不影响光标路径预览'] = function()
  child.lua_func(function()
    local dir = vim.env.VV_TEST_TMP
    local code = dir .. '/example.tsx'
    vim.fn.writefile({ "import icon from './icon.svg'", 'const Logo = () => <svg width="12" />' }, code)
    vim.fn.writefile({ '<?xml version="1.0"?>', '<!-- icon -->', '<svg width="20" height="10"></svg>' }, dir .. '/icon.svg')
    vim.cmd.edit(vim.fn.fnameescape(code))
    vim.api.nvim_win_set_cursor(0, { 1, 23 })
    local image = require('vv-utils.image')
    local target
    image.zoom = function(opts) target = opts.src end
    require('tools.image-preview').open({})
    eq(target, dir .. '/icon.svg')
  end)
end

T['表格内图片双向对齐列宽：大图撑宽表头横线、宽列小图与混合列落回所属列，关闭图片恢复紧凑列宽'] = function()
  child.lua_func(function()
    local api = vim.api
    local bit = require('bit')
    local function u32be(n)
      return string.char(
        bit.band(bit.rshift(n, 24), 0xFF),
        bit.band(bit.rshift(n, 16), 0xFF),
        bit.band(bit.rshift(n, 8), 0xFF),
        bit.band(n, 0xFF)
      )
    end
    local function write_png(target_path, width, height)
      local header = '\137PNG\r\n\26\n'
        .. u32be(13) .. 'IHDR' .. u32be(width) .. u32be(height)
        .. '\8\6\0\0\0\31\21\196\137'
      local fh = assert(io.open(target_path, 'wb'))
      fh:write(header .. string.rep('A', 32) .. '\0\0\0\0IEND\174B`\130')
      fh:close()
    end

    vim.o.columns = 120
    vim.o.lines = 45
    local dir = vim.env.VV_TEST_TMP
    write_png(dir .. '/sq.png', 120, 120) -- 10x20 单格下为 12x6 格

    local Image = require('vv-utils.image')
    Image.terminal._configure_for_test({
      cap = { supported = true, tmux = false, remote = false },
      cell_size = { width = 10, height = 20 },
      send = function() end,
    })

    local buf = api.nvim_get_current_buf()
    local win = api.nvim_get_current_win()
    api.nvim_buf_set_name(buf, dir .. '/table.md')
    api.nvim_buf_set_lines(buf, 0, -1, false, {
      '# Tables',
      '',
      '| A | B | C |',
      '| :---: | :---: | :---: |',
      '| ![1](./sq.png) | ![2](./sq.png) | ![3](./sq.png) |',
      '',
      '| 说明文字 | 缩略图 |',
      '| :--- | :---: |',
      '| 左侧纯文本单元格 | <img src="./sq.png" width="40"> |',
    })
    vim.bo[buf].filetype = 'markdown'
    vim.treesitter.start(buf)
    api.nvim_win_set_cursor(win, { 1, 0 })

    local spec = require('plugins.specs.code.render-markdown')
    spec.config(nil, spec.opts)
    local manager = require('render-markdown.core.manager')
    if not manager.attached(buf) then manager.attach(buf) end
    local ui = require('render-markdown.core.ui')
    ui.update(buf, win, 'WinResized', true)

    local img_ns
    wait(function()
      img_ns = api.nvim_get_namespaces()['render-markdown.image']
      return img_ns and #api.nvim_buf_get_extmarks(buf, img_ns, 0, -1, {}) == 2
    end, 2000, '两张表格的图片虚拟行均应挂载')
    vim.cmd.redraw({ bang = true })

    local function delim_width(row0)
      for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ui.ns, { row0, 0 }, { row0, -1 }, { details = true })) do
        local vt = m[4].virt_text
        if vt and vt[1] and vt[1][1]:find('─', 1, true) then
          return api.nvim_strwidth(vt[1][1])
        end
      end
      return 0
    end

    -- 表 1：每张图 12 列 + 左右 padding 各 1 = 列宽 14；总表宽 = 1 + 14 + 1 + 14 + 1 + 14 + 1 = 46
    eq(delim_width(3), 46, '窄文本列应按 12 列方图自动撑宽分隔横线到 46 列')

    local marks = api.nvim_buf_get_extmarks(buf, img_ns, 0, -1, { details = true })
    local by_row = {}
    for _, m in ipairs(marks) do by_row[m[2]] = m[4].virt_lines end

    -- 表 1（row 4）：第 1 列起点 2（左竖线 1 + 左内边距 1），列间间距 3（右内边距 1 + 竖线 1 + 左内边距 1）
    local vl1 = assert(by_row[4], '表 1 图片行应有虚拟行')
    eq(#vl1, 6, '120x120 方图在 10x20 字符格下高 6 行')
    eq(vl1[1][1][1], '  ', '第 1 列图片前导应对齐列内边距（2 格）')
    eq(vl1[1][3][1], '   ', '第 1 列与第 2 列图片之间应跨过分隔列与两侧内边距（3 格）')
    eq(vl1[1][5][1], '   ', '第 2 列与第 3 列图片之间应跨过分隔列与两侧内边距（3 格）')

    -- 表 2（row 8）：左列无图（「左侧纯文本单元格」宽 16 + padding 2 = 18），右列 `<img src="./sq.png" width="40">` 宽 31 + 2 = 33
    -- 右列内容槽位起点 = 1 + 18 + 1 + 1 = 21，槽宽 31，4 列缩略图居中偏移 = floor((31 - 4) / 2) = 13 -> col0 = 34
    local vl2 = assert(by_row[8], '表 2 混合行应有虚拟行')
    eq(#vl2, 2, 'width=40 缩略方图应为 4x2 格')
    eq(vl2[1][1][1], (' '):rep(34), '混合行与宽列 HTML 缩略图应跨过左列文本并居中落在第 2 列下方（col0=34）')

    -- 关闭内联图片后，表 1 分隔线应收回紧凑文本列宽（每列 'A' + padding 2 -> | :---: | 为 7? trimmed 下为 1 + 3*3 + 3 = 13）
    vim.cmd('VVMarkdownImageToggle')
    wait(function() return delim_width(3) < 20 end, 1500, '关闭图片后窄列表格应收回紧凑文本宽度')
  end)
end

return T
