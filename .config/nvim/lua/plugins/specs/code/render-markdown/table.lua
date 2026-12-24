-- render-markdown 表格与 vv-utils.image.inline 列对齐桥接层：
-- 1. 在 TableParser:cols 阶段按单元格内图片尺寸撑宽窄列（使表头、横线与单元格文字同步居中/对齐，且不触发 conceal_lines）
-- 2. 在 TableParser:parse 完成后记录各单元格最终分配的屏幕显示列区间与对齐方式，供内联图片装入对应列槽位

local api = vim.api
local Image = require('vv-utils.image')
local Lru = require('vv-utils.lru')
local Path = require('vv-utils.path')
local uv = vim.uv

local M = {}

local attached = false
local cap_supported ---@type boolean?
local probing = false

local header_cache = Lru.new({ max_size = 128 })
local buf_states = {} ---@type table<integer, table>
local pending_refresh = {} ---@type table<integer, boolean>

local cleanup_aug = api.nvim_create_augroup('vv-markdown.table-image-layout', { clear = true })
api.nvim_create_autocmd({ 'BufUnload', 'BufWipeout' }, {
  group = cleanup_aug,
  callback = function(ev)
    buf_states[ev.buf] = nil
    pending_refresh[ev.buf] = nil
  end,
})

local function ensure_terminal_cap()
  if cap_supported ~= nil or probing then return end
  probing = true
  Image.probe(function(cap)
    probing = false
    cap_supported = cap and cap.supported == true or false
  end)
end

---@param buf integer
---@return boolean
function M.should_align(buf)
  ensure_terminal_cap()
  if cap_supported ~= true then return false end
  local ImageAdapter = require('plugins.specs.code.render-markdown.image')
  return ImageAdapter.is_enabled(buf)
end

---@param buf integer
---@param fallback_win? integer
---@return integer avail_cols
---@return integer avail_rows
local function measure_windows(buf, fallback_win)
  local min_cols = math.huge
  local min_rows = math.huge
  local found = false

  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if api.nvim_win_is_valid(win) then
      local is_float = api.nvim_win_get_config(win).relative ~= ''
      if not is_float and not vim.wo[win].diff then
        local c, r = Image.terminal.win_box(win, { reserved_rows = 2 })
        min_cols = math.min(min_cols, c)
        min_rows = math.min(min_rows, r)
        found = true
      end
    end
  end

  if not found and fallback_win and api.nvim_win_is_valid(fallback_win) then
    local c, r = Image.terminal.win_box(fallback_win, { reserved_rows = 2 })
    return c, r
  end

  if not found then return 0, 0 end
  return min_cols, min_rows
end

---@param buf integer
---@param src string
---@return integer? width
---@return integer? height
local function lookup_pixel_size(buf, src)
  local ImageAdapter = require('plugins.specs.code.render-markdown.image')
  local mem_w, mem_h = ImageAdapter.known_image_size(buf, src)
  if mem_w and mem_h then return mem_w, mem_h end

  if src:find('^https?://') or src:find('^data:') then
    return nil, nil
  end

  local local_path = Path.resolve(Path.get_cwd(), Path.from_uri(src))
  local stat = uv.fs_stat(local_path)
  if not stat or stat.type ~= 'file' then return nil, nil end

  local cached = header_cache:get(local_path)
  if cached
    and cached.sec == stat.mtime.sec
    and cached.nsec == stat.mtime.nsec
    and cached.size == stat.size
  then
    if cached.width > 0 and cached.height > 0 then
      return cached.width, cached.height
    end
    return nil, nil
  end

  local meta = Image.inspect(local_path)
  local w = (meta and meta.width) or 0
  local h = (meta and meta.height) or 0
  header_cache:set(local_path, {
    sec = stat.mtime.sec,
    nsec = stat.mtime.nsec,
    size = stat.size,
    width = w,
    height = h,
  })
  if w > 0 and h > 0 then return w, h end
  return nil, nil
end

---@param buf integer
---@param win_cols integer
---@param win_rows integer
---@param max_height integer|false
---@param item VVInlineImageItem
---@return integer? cols
local function measure_item_cols(buf, win_cols, win_rows, max_height, item)
  local px_w, px_h = lookup_pixel_size(buf, item.src)
  if (not px_w or not px_h) and item.width_px and item.width_px > 0 and item.height_px and item.height_px > 0 then
    px_w, px_h = item.width_px, item.height_px
  end
  if not px_w or not px_h then return nil end

  local cell = Image.terminal.cell_size()
  local cap_w = math.max(1, win_cols)
  if item.width_px and item.width_px > 0 then
    cap_w = math.min(cap_w, math.max(1, math.ceil(item.width_px / math.max(1, cell.width))))
  end

  local cap_h = math.max(1, max_height and math.min(win_rows, max_height) or win_rows)
  if item.height_px and item.height_px > 0 then
    cap_h = math.min(cap_h, math.max(1, math.ceil(item.height_px / math.max(1, cell.height))))
  end

  local cols_needed = Image.terminal.fit_cells(px_w, px_h, cap_w, cap_h)
  return cols_needed
end

---@param row_ts TSNode
---@return integer[]
local function extract_pipe_cols(row_ts)
  local pipes = {}
  for child in row_ts:iter_children() do
    if child:type() == '|' then
      local _, sc = child:start()
      pipes[#pipes + 1] = sc
    end
  end
  table.sort(pipes)
  return pipes
end

---@param pipes integer[]
---@param byte_col integer
---@return integer?
local function find_pipe_col(pipes, byte_col)
  for i = 1, #pipes - 1 do
    if byte_col >= pipes[i] and byte_col < pipes[i + 1] then
      return i
    end
  end
  return nil
end

---@param buf integer
---@return table
local function ensure_state(buf)
  local state = buf_states[buf]
  if not state then
    state = {
      context = nil,
      prev_sig = '',
      sig = '',
      sig_parts = {},
      aligned = false,
      has_table = false,
      rows = {},
      spans = {},
      widened_keys = {},
    }
    buf_states[buf] = state
  end
  return state
end

---在 render-markdown 新一轮语法树解析开始时重置当前 buffer 的表格列缓存
---@param ctx { buf: integer }
function M.begin_parse(ctx)
  local buf = ctx.buf
  local ok, Context = pcall(require, 'render-markdown.request.context')
  local req_ctx = ok and Context.cache and Context.cache[buf] or nil
  local prev = buf_states[buf]
  if prev and req_ctx and prev.context == req_ctx then
    return
  end

  local tick = api.nvim_buf_is_valid(buf) and api.nvim_buf_get_changedtick(buf) or 0
  buf_states[buf] = {
    context = req_ctx,
    tick = tick,
    prev_sig = prev and prev.sig or '',
    sig = '',
    sig_parts = {},
    aligned = M.should_align(buf),
    has_table = false,
    rows = {},
    spans = {},
    widened_keys = (prev and prev.tick == tick) and prev.widened_keys or {},
  }
end

---在 TableParser:cols 阶段按单元格内已知图片列宽撑宽对应表格列
---@param context table
---@param tbl_config table
---@param delim table
---@param cols table[]
function M.expand_cols(context, tbl_config, delim, cols)
  local buf = context.buf
  if not M.should_align(buf) then return end
  if tbl_config.cell ~= 'trimmed' and tbl_config.cell ~= 'padded' then return end

  local delim_ts = delim and delim.get and delim:get()
  local table_ts = delim_ts and delim_ts:parent()
  if not table_ts or table_ts:type() ~= 'pipe_table' then return end

  local win_cols, win_rows = measure_windows(buf, context.win)
  if win_cols <= 0 then return end

  local t_sr, _, t_er, t_ec = table_ts:range()
  local last_row = (t_ec == 0 and t_er > t_sr) and (t_er - 1) or t_er
  local scan_min, scan_max = t_sr, last_row
  if last_row - t_sr > 80 and api.nvim_win_is_valid(context.win) then
    local top = math.max(0, vim.fn.line('w0', context.win) - 1 - 20)
    local bot = vim.fn.line('w$', context.win) - 1 + 20
    scan_min = math.max(t_sr, top)
    scan_max = math.min(last_row, bot)
  end

  local Parser = require('plugins.specs.code.render-markdown.parser')
  local raw_items = Parser.collect_raw_items(buf, scan_min, scan_max)
  if #raw_items == 0 then return end

  local items_by_row = {}
  for _, it in ipairs(raw_items) do
    local list = items_by_row[it.row]
    if not list then
      list = {}
      items_by_row[it.row] = list
    end
    list[#list + 1] = it
  end

  local max_height = require('plugins.specs.code.render-markdown.image').max_height()
  local num_cols = #cols

  for row_ts in table_ts:iter_children() do
    local rtype = row_ts:type()
    if rtype == 'pipe_table_header' or rtype == 'pipe_table_row' then
      local r_sr = row_ts:start()
      local row_items = items_by_row[r_sr]
      if row_items then
        local pipes = extract_pipe_cols(row_ts)
        if #pipes == num_cols + 1 then
          table.sort(row_items, function(a, b) return a.col < b.col end)
          local row_col_w = {}
          for _, it in ipairs(row_items) do
            local col_idx = find_pipe_col(pipes, it.col)
            if col_idx then
              local w = measure_item_cols(buf, win_cols, win_rows, max_height, it)
              if w and w > 0 then
                local prev = row_col_w[col_idx]
                row_col_w[col_idx] = prev and (prev + 2 + w) or w
              end
            end
          end
          for col_idx, img_w in pairs(row_col_w) do
            cols[col_idx].width = math.max(cols[col_idx].width, img_w + 2 * tbl_config.padding)
          end
        end
      end
    end
  end
end

---@param cols_meta { width: integer, align: VVInlineImageAlign }[]
---@param pipes integer[]
---@param prefix_w integer
---@param pad integer
---@param clamped boolean
---@return table[]
local function build_row_slots(cols_meta, pipes, prefix_w, pad, clamped)
  local slots = {}
  local cursor = prefix_w
  for i, col in ipairs(cols_meta) do
    local col_outer = cursor + 1
    local inner_w = math.max(1, col.width - 2 * pad)
    local inner_col = inner_w < col.width and (col_outer + pad) or col_outer
    slots[i] = {
      byte_start = pipes[i],
      byte_end = pipes[i + 1],
      col_idx = i,
      clamped = clamped,
      box = {
        col = inner_col,
        width = inner_w,
        align = col.align,
      },
    }
    cursor = col_outer + col.width
  end
  return slots, cursor
end

---在 TableParser:parse 完成后记录各表格行与整表区间的最终列槽位
---@param context table
---@param tbl_config table
---@param data table
function M.record_table(context, tbl_config, data)
  local buf = context.buf
  local state = ensure_state(buf)
  state.has_table = true

  if not M.should_align(buf) then return end
  if tbl_config.cell ~= 'trimmed' and tbl_config.cell ~= 'padded' then return end

  local cols_meta = {}
  local total_w = 1
  for i, col in ipairs(data.cols) do
    local align = (col.alignment == 'center' or col.alignment == 'right') and col.alignment or 'left'
    cols_meta[i] = { width = col.width, align = align }
    total_w = total_w + col.width + 1
  end

  local win_cols = measure_windows(buf, context.win)
  local clamped = data.layout.wrap and win_cols > 0 and (total_w >= win_cols - 1) or false
  local pad = tbl_config.padding
  local default_prefix_w = data.layout.col or 0

  for _, row in ipairs(data.rows) do
    local r = row.node.start_row
    local prefix_w = 0
    local pref = data.prefixes and data.prefixes[r]
    if pref then
      for _, chunk in ipairs(pref) do
        prefix_w = prefix_w + api.nvim_strwidth(chunk[1] or '')
      end
    else
      local line = api.nvim_buf_get_lines(buf, r, r + 1, false)[1] or ''
      prefix_w = api.nvim_strwidth(line:sub(1, row.pipes[1].start_col))
    end
    default_prefix_w = prefix_w

    local pipe_cols = {}
    for idx, p in ipairs(row.pipes) do
      pipe_cols[idx] = p.start_col
    end

    local slots, end_cursor = build_row_slots(cols_meta, pipe_cols, prefix_w, pad, clamped)
    state.rows[r] = slots
    state.sig_parts[#state.sig_parts + 1] = ('%d:%d:%d'):format(r, prefix_w, end_cursor)
    for i, s in ipairs(slots) do
      state.sig_parts[#state.sig_parts + 1] = ('%d=%d+%d:%s'):format(i, s.box.col, s.box.width, s.box.align)
    end
  end

  local delim_ts = data.delim and data.delim.get and data.delim:get()
  local table_ts = delim_ts and delim_ts:parent()
  if table_ts and table_ts:type() == 'pipe_table' then
    local t_sr, _, t_er, t_ec = table_ts:range()
    local last_row = (t_ec == 0 and t_er > t_sr) and (t_er - 1) or t_er
    state.spans[#state.spans + 1] = {
      start_row = t_sr,
      end_row = last_row,
      cols = cols_meta,
      padding = pad,
      prefix_w = default_prefix_w,
      clamped = clamped,
    }
  end
end

---@param buf integer
---@param state table
---@param row integer
---@return table[]?
local function resolve_row_slots(buf, state, row)
  local direct = state.rows[row]
  if direct then return direct end

  for _, span in ipairs(state.spans) do
    if row >= span.start_row and row <= span.end_row then
      local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      if not line then return nil end
      local pipes = {}
      local pos = 1
      while true do
        local s = line:find('|', pos, true)
        if not s then break end
        -- 跳过转义竖线 \|
        if s == 1 or line:byte(s - 1) ~= 92 then
          pipes[#pipes + 1] = s - 1
        end
        pos = s + 1
      end
      if #pipes == #span.cols + 1 then
        local slots = build_row_slots(span.cols, pipes, span.prefix_w, span.padding, span.clamped)
        state.rows[row] = slots
        return slots
      end
    end
  end

  return nil
end

---为提取出的内联图片项附加所属表格单元格的水平列槽位（box）
---@param buf integer
---@param items VVInlineImageItem[]
---@return VVInlineImageItem[]
function M.attach_boxes(buf, items)
  local state = buf_states[buf]
  if not state or not state.aligned or #items == 0 then return items end

  for _, item in ipairs(items) do
    local slots = resolve_row_slots(buf, state, item.row)
    if slots then
      for _, slot in ipairs(slots) do
        if item.col >= slot.byte_start and item.col < slot.byte_end then
          item.box = slot.box
          break
        end
      end
    end
  end

  return items
end

---在 image.render 调用 controller:render 前核对表格列签名；列布局变化时使视口缓存失效以重算 box
---@param buf integer
---@param controller VVInlineImageController
function M.sync_before_render(buf, controller)
  local state = buf_states[buf]
  if not state then return end
  state.sig = table.concat(state.sig_parts, '|')
  if state.sig ~= state.prev_sig then
    state.prev_sig = state.sig
    controller:invalidate(buf)
  end
end

---请求 render-markdown 重新排版指定 buffer（用于开关切换、冷启动探测完成或远程图片下载完成后补齐列宽）
---@param buf integer
function M.refresh_markdown(buf)
  if pending_refresh[buf] or not api.nvim_buf_is_valid(buf) then return end
  pending_refresh[buf] = true

  vim.schedule(function()
    pending_refresh[buf] = nil
    if not api.nvim_buf_is_valid(buf) then return end

    local m_ok, manager = pcall(require, 'render-markdown.core.manager')
    local s_ok, rm_state = pcall(require, 'render-markdown.state')
    local u_ok, ui = pcall(require, 'render-markdown.core.ui')
    if not (m_ok and s_ok and u_ok and manager.attached(buf) and rm_state.get(buf).enabled) then
      return
    end

    local wins = vim.fn.win_findbuf(buf)
    local target_win = wins[1]
    if target_win and api.nvim_win_is_valid(target_win) then
      ui.update(buf, target_win, 'VVImageTableSync', true)
    end
  end)
end

---图片虚拟行刷新后：若冷启动时尚未完成终端探测，或异步远程图片实际宽度大于未触顶的当前列槽宽，补一次表格重排
---@param buf integer
---@param controller VVInlineImageController
function M.on_images_flushed(buf, controller)
  local state = buf_states[buf]
  if not state or not state.has_table then return end
  if not M.should_align(buf) then return end

  if not state.aligned then
    M.refresh_markdown(buf)
    return
  end

  local win_cols, win_rows = measure_windows(buf)
  if win_cols <= 0 then return end
  local max_height = require('plugins.specs.code.render-markdown.image').max_height()
  local Parser = require('plugins.specs.code.render-markdown.parser')

  for row, slots in pairs(state.rows) do
    local items = Parser.collect_raw_items(buf, row, row)
    if #items > 0 then
      local col_needed = {}
      for _, it in ipairs(items) do
        for _, slot in ipairs(slots) do
          if not slot.clamped and it.col >= slot.byte_start and it.col < slot.byte_end then
            local w = measure_item_cols(buf, win_cols, win_rows, max_height, it)
            if w and w > 0 then
              local prev = col_needed[slot.col_idx]
              col_needed[slot.col_idx] = prev and (prev + 2 + w) or w
            end
            break
          end
        end
      end
      for col_idx, needed in pairs(col_needed) do
        local slot = slots[col_idx]
        local wkey = ('%d:%d'):format(row, col_idx)
        if slot and needed > slot.box.width and not state.widened_keys[wkey] then
          state.widened_keys[wkey] = true
          M.refresh_markdown(buf)
          return
        end
      end
    end
  end
end

---@param buf integer
function M.clear(buf)
  buf_states[buf] = nil
  pending_refresh[buf] = nil
end

---幂等挂载 render-markdown TableParser 的列宽扩展与结果记录钩子
function M.attach()
  if attached then return end
  local ok, TableParser = pcall(require, 'render-markdown.parser.table')
  if not ok or type(TableParser) ~= 'table' then return end
  attached = true

  local orig_cols = TableParser.cols
  TableParser.cols = function(self, node)
    local cols = orig_cols(self, node)
    if cols then
      pcall(M.expand_cols, self.context, self.config, node, cols)
    end
    return cols
  end

  local orig_parse = TableParser.parse
  TableParser.parse = function(self, root, marks)
    local data = orig_parse(self, root, marks)
    if data then
      pcall(M.record_table, self.context, self.config, data)
    end
    return data
  end
end

return M
