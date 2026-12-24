-- Markdown / HTML 图片语法提取与路径归一化（供 render-markdown 内联图片适配层使用）
-- 自动排除代码块（围栏 / 缩进 / 行内）与 HTML 注释（块级 / 行内跨行）

local api = vim.api
local Path = require('vv-utils.path')
local uv = vim.uv

local M = {}

---@param raw string
---@param base_dir string
---@param get_project_root fun(): string?
---@return string?
local function resolve_destination(raw, base_dir, get_project_root)
  if type(raw) ~= 'string' then return nil end
  local dest = vim.trim(raw)
  if dest:sub(1, 1) == '<' and dest:sub(-1) == '>' then
    dest = vim.trim(dest:sub(2, -2))
  end
  if dest == '' or dest:sub(1, 1) == '#' then return nil end

  if dest:find('^data:image/') or dest:find('^file://') then
    return dest
  end

  if dest:find('^https?://') then
    -- GitHub /blob/<ref>/path 页面返回 HTML 而非图片字节，自动归一到 raw.githubusercontent.com
    local gh_repo, gh_rest = dest:match('^https://github%.com/([^/]+/[^/]+)/blob/([^?#]+)$')
    if gh_repo and gh_rest then
      return ('https://raw.githubusercontent.com/%s/%s'):format(gh_repo, gh_rest)
    end
    return dest
  end

  local clean_local = vim.uri_decode((dest:gsub('[?#].*$', '')))
  if clean_local == '' then return nil end

  if clean_local:sub(1, 2) == '~/' or clean_local:sub(1, 2) == '~\\' then
    local home_dir = uv.os_homedir() or vim.fn.expand('~')
    return Path.resolve(home_dir, clean_local:sub(3))
  end

  -- 单斜杠可表示仓库根；UNC 和盘符路径绝不套用仓库回退
  if clean_local:match('^/[^/]') and not uv.fs_stat(clean_local) then
    local root_dir = get_project_root()
    if root_dir then
      local candidate = Path.resolve(root_dir, clean_local:sub(2))
      if uv.fs_stat(candidate) then return candidate end
    end
  end

  return Path.resolve(base_dir, clean_local)
end

-- 跳过完整的带引号属性值，避免把 data-src 或 alt 文本中的 src 当成图片地址
local function html_attrs(tag)
  local attrs = {}
  local pos = 1
  while true do
    local _, last, name = tag:find('%s+([^%s=/>]+)%s*=%s*', pos)
    if not last then break end
    pos = last + 1
    local quote = tag:sub(pos, pos)
    local value
    if quote == '"' or quote == "'" then
      local close = tag:find(quote, pos + 1, true)
      if not close then break end
      value = tag:sub(pos + 1, close - 1)
      pos = close + 1
    else
      value = tag:match('^[^%s>]*', pos)
      pos = pos + #value
    end
    attrs[name:lower()] = value
  end
  return attrs
end

local function image_destination(node, buf, refs)
  local description
  for child in node:iter_children() do
    local kind = child:type()
    if kind == 'link_destination' then
      return vim.treesitter.get_node_text(child, buf)
    elseif kind == 'link_label' then
      local label = vim.treesitter.get_node_text(child, buf):lower()
      if label ~= '[]' then return refs[label] end
    elseif kind == 'image_description' then
      description = vim.treesitter.get_node_text(child, buf):lower()
    end
  end
  if description then return refs['[' .. description .. ']'] end
end

---@param node TSNode?
---@return boolean
local function inside_code_block(node)
  local cur = node
  while cur do
    local t = cur:type()
    if t == 'fenced_code_block' or t == 'indented_code_block' or t == 'code_fence_content' or t == 'code_span' then
      return true
    end
    cur = cur:parent()
  end
  return false
end

---@param text string
---@param byte_idx integer
---@param base_row integer
---@param base_col integer
---@return integer row
---@return integer col
local function offset_to_pos(text, byte_idx, base_row, base_col)
  local prefix = text:sub(1, byte_idx - 1)
  local _, nl_count = prefix:gsub('\n', '\n')
  local last_nl = prefix:match('.*()\n')
  local col = last_nl and (byte_idx - last_nl - 1) or (base_col + byte_idx - 1)
  return base_row + nl_count, col
end

---@param text string
---@param base_row integer
---@param base_col integer
---@return { sr: integer, sc: integer, er: integer, ec: integer }[]?
local function collect_comment_spans(text, base_row, base_col)
  if not text:find('<!--', 1, true) then return nil end
  local spans = {}
  local pos = 1
  while true do
    local cs, ce = text:find('<!%-%-.-%-%->', pos)
    if not cs then
      cs = text:find('<!%-%-', pos)
      if cs then ce = #text end
    end
    if not cs then break end
    local sr, sc = offset_to_pos(text, cs, base_row, base_col)
    local er, ec = offset_to_pos(text, ce + 1, base_row, base_col)
    spans[#spans + 1] = { sr = sr, sc = sc, er = er, ec = ec }
    pos = ce + 1
  end
  return #spans > 0 and spans or nil
end

---@param row integer
---@param col integer
---@param spans { sr: integer, sc: integer, er: integer, ec: integer }[]?
---@return boolean
local function pos_in_spans(row, col, spans)
  if not spans then return false end
  for _, sp in ipairs(spans) do
    local after_start = (row > sp.sr) or (row == sp.sr and col >= sp.sc)
    local before_end = (row < sp.er) or (row == sp.er and col < sp.ec)
    if after_start and before_end then return true end
  end
  return false
end

local md_query_cache
local inline_query_cache

local function get_queries()
  if not md_query_cache then
    local ok, q = pcall(vim.treesitter.query.parse, 'markdown', [[
      (link_reference_definition
        (link_label) @ref_label
        (link_destination) @ref_dest)
      (html_block) @html_block
    ]])
    if ok then md_query_cache = q end
  end
  if not inline_query_cache then
    local ok, q = pcall(vim.treesitter.query.parse, 'markdown_inline', [[
      (image) @image
      (html_tag) @html_tag
    ]])
    if ok then inline_query_cache = q end
  end
  return md_query_cache, inline_query_cache
end

---使用 Treesitter 提取指定行区间内的原始 Markdown 与 HTML 图片节点（不附加表格列槽位）
---@param buf integer
---@param min_row integer 0-based inclusive
---@param max_row integer 0-based inclusive
---@return VVInlineImageItem[]
function M.collect_raw_items(buf, min_row, max_row)
  local ok_parser, parser = pcall(vim.treesitter.get_parser, buf, 'markdown')
  if not ok_parser or not parser then return {} end

  pcall(function() parser:parse({ min_row, max_row + 1 }) end)
  local md_trees = parser:trees()
  if not md_trees or not md_trees[1] then return {} end
  local md_root = md_trees[1]:root()

  local md_query, inline_query = get_queries()
  if not md_query then return {} end

  local buf_name = api.nvim_buf_get_name(buf)
  local base_dir = (buf_name ~= '' and vim.fs.dirname(buf_name)) or Path.get_cwd()
  local cached_root
  local root_resolved = false
  local function get_project_root()
    if not root_resolved then
      root_resolved = true
      cached_root = Path.find_root(base_dir)
    end
    return cached_root
  end

  -- 1. 收集全文件的参考式链接定义 [label]: destination（忽略大小写）
  local ref_defs = {}
  for id, node in md_query:iter_captures(md_root, buf, 0, -1) do
    if md_query.captures[id] == 'ref_label' then
      local parent = node:parent()
      if parent then
        local label_txt = vim.treesitter.get_node_text(node, buf):lower()
        for child in parent:iter_children() do
          if child:type() == 'link_destination' then
            ref_defs[label_txt] = ref_defs[label_txt] or vim.treesitter.get_node_text(child, buf)
            break
          end
        end
      end
    end
  end

  local items = {}
  local seen_positions = {}

  local function push_item(row, col, raw_src, width_px, height_px)
    if row < min_row or row > max_row then return end
    local pos_sig = row .. ':' .. col
    if seen_positions[pos_sig] then return end
    local resolved = resolve_destination(raw_src, base_dir, get_project_root)
    if not resolved then return end
    seen_positions[pos_sig] = true
    items[#items + 1] = {
      row = row,
      col = col,
      src = resolved,
      width_px = width_px,
      height_px = height_px,
    }
  end

  local function scan_html_snippet(text, base_row, base_col)
    local clean_text = text:gsub('<!%-%-.-%-%->', function(comment)
      return (comment:gsub('[^\n]', ' '))
    end):gsub('<!%-%-.*$', function(comment)
      return (comment:gsub('[^\n]', ' '))
    end)

    local init_pos = 1
    while true do
      local s, e, tag = clean_text:find('(<[Ii][Mm][Gg]%s[^>]*>)', init_pos)
      if not s then break end
      init_pos = e + 1

      local attrs = html_attrs(tag)
      if attrs.src and attrs.src ~= '' then
        local _, col = offset_to_pos(text, s, base_row, base_col)
        local anchor_row = offset_to_pos(text, e, base_row, base_col)
        if anchor_row >= min_row and anchor_row <= max_row then
          push_item(anchor_row, col, attrs.src, tonumber(attrs.width), tonumber(attrs.height))
        end
      end
    end
  end

  -- 2. 扫描顶层 markdown 的 html_block
  for id, node in md_query:iter_captures(md_root, buf, min_row, max_row + 1) do
    if md_query.captures[id] == 'html_block' and not inside_code_block(node) then
      local sr, sc = node:range()
      scan_html_snippet(vim.treesitter.get_node_text(node, buf), sr, sc)
    end
  end

  -- 3. 扫描直接子级 markdown_inline 的 (image) 与行内 (html_tag)
  local inline_lt = parser:children() and parser:children()['markdown_inline']
  if inline_lt and inline_query then
    pcall(function() inline_lt:parse({ min_row, max_row + 1 }) end)
    for _, tree in ipairs(inline_lt:trees()) do
      local root = tree:root()
      local tr_sr, tr_sc, tr_er = root:range()
      if tr_er >= min_row and tr_sr <= max_row then
        local host_md_node = md_root:named_descendant_for_range(tr_sr, tr_sc, tr_sr, tr_sc)
        if not inside_code_block(host_md_node) then
          local comment_spans
          local spans_checked = false
          local function in_inline_comment(row, col)
            if not spans_checked then
              spans_checked = true
              comment_spans = collect_comment_spans(vim.treesitter.get_node_text(root, buf), tr_sr, tr_sc)
            end
            return pos_in_spans(row, col, comment_spans)
          end

          for id, node in inline_query:iter_captures(root, buf, min_row, max_row + 1) do
            local cap = inline_query.captures[id]
            local sr, sc, er = node:range()
            if not inside_code_block(node) and not in_inline_comment(sr, sc) then
              if cap == 'image' then
                local dest_text = image_destination(node, buf, ref_defs)
                if dest_text then
                  -- Markdown 反斜杠转义只用于标点，不处理 HTML 属性
                  dest_text = dest_text:gsub('\\([%p])', '%1')
                  push_item(math.min(er, max_row), sc, dest_text, nil, nil)
                end
              elseif cap == 'html_tag' then
                scan_html_snippet(vim.treesitter.get_node_text(node, buf), sr, sc)
              end
            end
          end
        end
      end
    end
  end

  return items
end

---使用 Treesitter 提取指定行区间内的 Markdown 与 HTML 图片节点，并附加当前激活的表格单元格列槽位
---@param buf integer
---@param min_row integer 0-based inclusive
---@param max_row integer 0-based inclusive
---@return VVInlineImageItem[]
function M.collect_items(buf, min_row, max_row)
  local items = M.collect_raw_items(buf, min_row, max_row)
  if #items == 0 then return items end
  return require('plugins.specs.code.render-markdown.table').attach_boxes(buf, items)
end

return M
