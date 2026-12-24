-- Markdown 的折叠和展开装饰共用同一份 HTML 解析结果。开合状态由 UFO 和窗口持有
local api = vim.api
local ts = vim.treesitter
local icons = require('vv-icons').ns.ui
local summary_hl = 'VVMarkdownSummary'
local open_icon = icons.fold_open .. ' '
local M = {}

---@class MarkdownDetailsBlock
---@field last integer 包含结束标签的行，和 UFO 一样从 0 开始
---@field title string
---@field open boolean

---@class MarkdownDetailsIndex
---@field tick integer
---@field blocks table<integer, MarkdownDetailsBlock>
---@field marks render.md.Mark[]
---@field labels { row: integer, col: integer, fold_start: boolean, text: string }[]

local indexes = {} ---@type table<integer, MarkdownDetailsIndex>

local function has_open(buf, tag)
  for child in tag:iter_children() do
    if child:type() == 'attribute' and ts.get_node_text(child:named_child(0), buf):lower() == 'open' then
      return true
    end
  end
  return false
end

local function tag_pair(buf, element, name)
  if element:type() ~= 'element' then return end
  local first = element:named_child(0)
  local last = element:named_child(element:named_child_count() - 1)
  if first:type() == 'start_tag' and last:type() == 'end_tag'
    and ts.get_node_text(first:named_child(0), buf):lower() == name then
    return first, last
  end
end

local function hide_tag(marks, tag)
  local row, col, last, end_col = tag:range()
  marks[#marks + 1] = {
    start_row = row, start_col = col, conceal = true,
    opts = { end_row = last, end_col = end_col, conceal = '' },
  }
end

-- 只取直接子元素，外层缺少 summary 时不能借用内层标题
local function summary(buf, element, marks)
  for child in element:iter_children() do
    local first, last = tag_pair(buf, child, 'summary')
    if first then
      local row, col = first:end_()
      local end_row, end_col = last:start()
      marks[#marks + 1] = {
        start_row = row, start_col = col, conceal = false,
        opts = { end_row = end_row, end_col = end_col, hl_group = summary_hl },
      }

      -- 从同一组标签边界生成装饰和标题，保留行间空格，不把属性内的 > 当成标签末尾
      local tags = ts.query.parse('html', '[(start_tag) (end_tag) (self_closing_tag) (comment)] @tag')
      local text = ts.get_node_text(child, buf)
      local _, _, base = child:start()
      local parts, pos = {}, 1
      for _, tag in tags:iter_captures(child, buf) do
        local _, _, from, _, _, to = tag:range(true)
        parts[#parts + 1] = text:sub(pos, from - base)
        pos = to - base + 1
        hide_tag(marks, tag)
      end
      return vim.trim((table.concat(parts):gsub('%s+', ' '))), child
    end
  end
end

local function html_root(buf)
  local parser = ts.get_parser(buf, 'markdown')
  if not parser then return end
  local root = parser:parse()[1]:root()
  local query = ts.query.parse('markdown', '(html_block) @block')
  local _, block = query:iter_captures(root, buf)()
  if not block then return end

  -- Markdown 用 injection.combined 合并所有 html_block。只解析首块所在区域，
  -- 不用 parse(true) 连所有围栏代码一起解析。独立的 HTML 围栏树不从这一行开始
  local row = block:start()
  parser:parse({ row, row + 1 })
  local html = parser:children().html
  if not html then return end
  for _, tree in pairs(html:trees()) do
    if tree:root():start() == row then return tree:root() end
  end
end

local function collect(buf, index)
  local root = html_root(buf)
  if not root then return end

  local elements = ts.query.parse('html', '(element (start_tag) (end_tag)) @element')
  for _, element in elements:iter_captures(root, buf) do
    local first, last = tag_pair(buf, element, 'details')
    if first then
      local start_row, end_row = first:start(), last:end_()
      local title, heading = summary(buf, element, index.marks)
      hide_tag(index.marks, first)
      hide_tag(index.marks, last)

      -- 多行 summary 本身也是 HTML 折叠；单行 summary 只有和可折叠的 details 同行才共用箭头
      local label = heading or element
      local row, col = label:start()
      index.labels[#index.labels + 1] = {
        row = row, col = col, text = heading and '' or 'Details',
        fold_start = row < label:end_() or (row == start_row and start_row < end_row),
      }
      if start_row < end_row then
        index.blocks[start_row] = {
          last = end_row,
          title = title and title ~= '' and title or 'Details',
          open = has_open(buf, first),
        }
      end
    end
  end
end

---@return MarkdownDetailsIndex
local function get_index(buf)
  local tick = api.nvim_buf_get_changedtick(buf)
  local cached = indexes[buf]
  if cached and cached.tick == tick then return cached end

  local index = { tick = tick, blocks = {}, marks = {}, labels = {} }
  collect(buf, index)
  if not cached then
    api.nvim_create_autocmd('BufUnload', {
      buffer = buf, once = true,
      callback = function() indexes[buf] = nil end,
    })
  end
  indexes[buf] = index
  return index
end

local function has_fold_column(win)
  local wo = vim.wo[win]
  return wo.foldenable and wo.foldcolumn ~= '0'
end

---由 render-markdown 管理光标行反隐藏和渲染开关，不接管普通 HTML 或围栏
---@param ctx render.md.handler.Context
---@return render.md.Mark[]
function M.render(ctx)
  if not ctx.last or vim.bo[ctx.buf].filetype ~= 'markdown' then return {} end
  local index = get_index(ctx.buf)
  if #index.labels == 0 then return index.marks end

  -- 折叠栏是窗口选项，不能把它缓存进按 changedtick 复用的解析结果
  local win = require('render-markdown.request.context').get(ctx.buf).win
  local gutter = has_fold_column(win)
  local marks = vim.list_extend({}, index.marks)
  for _, label in ipairs(index.labels) do
    local prefix = gutter and label.fold_start and '' or open_icon
    local text = prefix .. label.text
    if text ~= '' then
      marks[#marks + 1] = {
        start_row = label.row, start_col = label.col, conceal = true,
        opts = { virt_text = { { text, summary_hl } }, virt_text_pos = 'inline' },
      }
    end
  end
  return marks
end

---折起行绘制期间只查表，不触发解析。UFO 的标题回调行号从 1 开始
---@param ctx UfoFoldVirtTextHandlerContext
---@return UfoExtmarkVirtTextChunk[]?
function M.fold_text(ctx, first, last)
  local index = indexes[ctx.bufnr]
  local block = index and index.blocks[first - 1]
  if block and block.last == last - 1 then
    local prefix = has_fold_column(ctx.winid) and '' or icons.fold_closed .. ' '
    return { { prefix .. block.title, summary_hl } }
  end
end

---Markdown 章节和 HTML 是两棵独立的树。跨界的折叠会被 Vim 合并成一个更大的
---区间：内部标题截在结束标签前，外部标题若结束在块内则包含整个块
local function align_ranges(ranges, blocks)
  table.sort(ranges, function(a, b)
    if a.startLine == b.startLine then return a.endLine < b.endLine end
    return a.startLine > b.startLine
  end)
  local parents = {}
  for i = #ranges, 1, -1 do
    local range = ranges[i]
    while #parents > 0 and parents[#parents].endLine < range.startLine do
      parents[#parents] = nil
    end
    if blocks[range.startLine] then
      for j = #parents, 1, -1 do
        if parents[j].endLine >= range.endLine then break end
        parents[j].endLine = range.endLine
      end
    elseif #parents > 0 then
      local parent = parents[#parents]
      if blocks[parent.startLine] and range.endLine >= parent.endLine then
        -- 截断的章节若还跨着子 details，Vim 展开外层时会连子块一起展开
        -- 以接下来的第一个 details 起止标签为界，保留标题自身的折叠能力
        local boundary = parent.endLine
        for j = i - 1, 1, -1 do
          local row = ranges[j].startLine
          if row >= boundary then break end
          if blocks[row] then
            boundary = row
            break
          end
        end
        range.endLine = boundary - 1
      else
        range.endLine = math.min(range.endLine, parent.endLine)
      end
    end
    parents[#parents + 1] = range
  end
end

---用配对的 details 替换同一行的普通 HTML 折叠，保留其它折叠源的范围
---@param ranges UfoFoldingRange[]
---@return UfoFoldingRange[]
function M.folds(buf, ranges, initial)
  local blocks = get_index(buf).blocks
  if not next(blocks) then return ranges end
  local merged = {}
  for _, range in ipairs(ranges) do
    if not blocks[range.startLine] then merged[#merged + 1] = range end
  end
  for row, block in pairs(blocks) do
    merged[#merged + 1] = {
      startLine = row, endLine = block.last,
      kind = initial and not block.open and 'details_closed' or 'details',
    }
  end
  align_ranges(merged, blocks)
  return merged
end

return M
