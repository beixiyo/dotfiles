local T, child = dofile('tests/helpers.lua').new_set({
  'VV_ICONS', 'VV_TEST_UFO', 'VV_TEST_PROMISE', 'VV_TEST_RENDER_MD', 'VV_TEST_MD_PARSERS',
})

local function open_markdown(lines)
  child.lua_func(function(content)
    local api = vim.api
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_name(buf, vim.env.VV_TEST_TMP .. '/README.md')
    api.nvim_buf_set_lines(buf, 0, -1, false, content)
    vim.bo[buf].filetype = 'markdown'
    vim.treesitter.start(buf)
    require('plugins.specs.ui.ufo').config()
    wait(function() return vim.fn.foldlevel(1) > 0 end, 5000, 'UFO 未创建 Markdown 章节折叠')
    vim.cmd.redraw({ bang = true })
  end, lines)
end

T['默认收起嵌套 details，内部标题不吞掉结束标签后的正文'] = function()
  open_markdown({
    '# Doc', '', '<details data-open="true">', '<summary>部署 <b>步骤</b></summary>', '',
    '### 安装', '正文', '', '<details><summary>注意事项</summary>', '', '说明', '',
    '</details>', '', '</details>', '', '折叠外的正文', '',
    '<details open><summary>附录</summary>', '', '默认可见', '', '</details>',
  })
  child.lua_func(function()
    local fn = vim.fn
    eq(fn.foldclosed(1), -1, '章节应保持展开')
    eq(fn.foldclosedend(3), 15, '只折到配对的结束标签')
    local closed = require('vv-icons').ns.ui.fold_closed
    check(vim.startswith(fn.foldtextresult(3), closed .. ' 部署 步骤'), '应显示折叠图标和 summary 正文')
    eq(fn.foldclosed(17), -1, '外部正文不可被吞掉')
    eq(fn.foldclosed(19), -1, '带 open 的块初始应展开')
    vim.cmd('normal! 3Gza')
    vim.cmd.redraw({ bang = true })
    eq(fn.foldclosed(3), -1, 'za 应展开外层')
    eq(fn.foldclosedend(9), 13, '内层独立保持折叠')
    check(fn.foldtextresult(9):find('注意事项', 1, true), '同一行的 summary 也应有标题')
    vim.cmd('normal! 19Gza')
    vim.cmd.redraw({ bang = true })
    check(fn.foldtextresult(19):find('附录', 1, true), 'open 块手动收起时也应显示标题')
  end)
end

T['多级标题共享同一个结束边界，标题内的 HTML 属性不进入折叠文本'] = function()
  open_markdown({
    '# Doc', '', '<details>', '<summary>安装 <code title="a > b">CLI</code></summary>', '',
    '## 工具', '### 下载', '步骤一', '步骤二', '</details>', '', '外部正文',
  })
  child.lua_func(function()
    check(vim.fn.foldtextresult(3):find('安装 CLI', 1, true), '只应显示标题正文')
    vim.cmd('normal! 3Gza7Gza')
    eq(vim.fn.foldclosedend(7), 9, '嵌套章节不能逐层丢失最后一行正文')
  end)
end

T['只美化正文中的 details，代码围栏和注释里的示例不自动收起'] = function()
  child.lua([[vim.wo.foldcolumn = '1']])
  open_markdown({
    '# Demo', '', '<details open>', '<summary>标题</summary>', '', '正文', '', '</details>', '',
    '```html', '<details>', '<summary>示例</summary>', '</details>', '```', '',
    '<!--', '<details>', '<summary>注释</summary>', '</details>', '-->', '',
    '<details open><summary>同行</summary>', '', '正文', '', '</details>',
  })
  child.lua_func(function()
    local api = vim.api
    local buf = api.nvim_get_current_buf()
    local spec = require('plugins.specs.code.render-markdown')
    spec.config(nil, spec.opts)
    local manager = require('render-markdown.core.manager')
    if not manager.attached(buf) then manager.attach(buf) end
    local ui = require('render-markdown.core.ui')
    ui.update(buf, api.nvim_get_current_win(), 'WinResized', true)
    local function decoration(line, field)
      local row = line - 1
      for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ui.ns, { row, 0 }, { row, -1 }, { details = true })) do
        if mark[4][field] then return mark[4][field] end
      end
    end
    local function concealed(line) return decoration(line, 'conceal') ~= nil end
    wait(function() return concealed(4) end, 1500, '展开时应隐藏 summary 标签')
    check(concealed(3) and concealed(8), '展开时应隐藏 details 起止标签')
    check(not concealed(11) and not concealed(12), '围栏中的 HTML 示例必须保持原样')
    eq(vim.fn.foldclosed(11), -1, '不应收起围栏内的示例')
    eq(vim.fn.foldclosed(17), -1, '不应收起注释内的示例')

    local icon = require('vv-icons').ns.ui.fold_open
    eq(decoration(4, 'virt_text'), { { icon .. ' ', 'VVMarkdownSummary' } }, '独立标题行应保留展开箭头')
    eq(decoration(4, 'hl_group'), 'VVMarkdownSummary', '标题文字和箭头应使用同一高亮')
    eq(decoration(22, 'hl_group'), 'VVMarkdownSummary', '同行标题仍应着色')
    eq(decoration(22, 'virt_text'), nil, '折叠栏已显示展开箭头时不重复添加')
  end)
end

T['切换折叠栏时收起的标题始终只显示一个箭头'] = function()
  child.lua([[vim.wo.foldcolumn = '1']])
  open_markdown({
    '# Demo', '', '<details><summary>收起</summary>', '', '正文', '', '</details>', '',
    '<details open><summary>展开</summary>', '', '正文', '', '</details>',
  })
  child.lua_func(function()
    check(vim.startswith(vim.fn.foldtextresult(3), '收起'), '折叠栏已显示收起箭头时不重复添加')

    vim.wo.foldcolumn = '0'
    vim.cmd.redraw({ bang = true })
    -- 宽度变化的首帧会重算标题，下一帧才会读回 UFO 缓存
    vim.cmd.redraw({ bang = true })
    local closed = require('vv-icons').ns.ui.fold_closed
    check(vim.startswith(vim.fn.foldtextresult(3), closed .. ' 收起'), '隐藏折叠栏后，已收起的标题应补上箭头')
    eq(vim.fn.foldclosed(9), -1, '切换折叠栏不改变已展开块的状态')
  end)
end

T['同一文档分屏编辑后保留手动展开状态，重新折叠读取新标题'] = function()
  open_markdown({ '# Doc', '', '<details>', '<summary>旧标题</summary>', '', '正文', '', '</details>' })
  child.lua_func(function()
    local api = vim.api
    eq(vim.fn.foldclosed(3), 3, '初始应收起')
    vim.cmd('normal! 3Gza')
    vim.cmd.redraw({ bang = true })
    vim.cmd.vsplit()
    api.nvim_buf_set_lines(0, 3, 4, false, { '<summary>新标题</summary>' })
    api.nvim_buf_set_lines(0, -1, -1, false, { '', '```lua', 'return 1', '```' })
    api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
    wait(function() return vim.fn.foldlevel(10) > 1 end, 3000, '编辑后未重新计算代码块折叠')
    eq(vim.fn.foldclosed(3), -1, '编辑和分屏不应重置手动展开状态')
    vim.cmd('normal! 3Gza')
    vim.cmd.redraw({ bang = true })
    check(vim.fn.foldtextresult(3):find('新标题', 1, true), '重新折叠应使用最新标题')
  end)
end

return T
