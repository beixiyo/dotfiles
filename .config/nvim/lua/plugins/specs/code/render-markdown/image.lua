-- render-markdown.nvim 内联图片薄适配层
-- 将 Markdown Treesitter 提取器与插件的 on.render / on.clear 同帧重绘时序桥接到 vv-utils.image.inline

local api = vim.api
local Parser = require('plugins.specs.code.render-markdown.parser')
local TableLayout = require('plugins.specs.code.render-markdown.table')

local M = {}

local INLINE_MAX_HEIGHT = 18

local controller ---@type VVInlineImageController?
local pending_clears = {} ---@type table<integer, integer>

---@return VVInlineImageController
local function get_controller()
  if not controller then
    controller = require('vv-utils.image').inline.new({
      namespace = 'render-markdown.image',
      max_height = INLINE_MAX_HEIGHT,
      collect = Parser.collect_items,
      on_flush = function(buf)
        if controller then
          TableLayout.on_images_flushed(buf, controller)
        end
      end,
    })
  end
  return controller
end

---@return integer
function M.max_height()
  return INLINE_MAX_HEIGHT
end

---@param buf? integer
---@return boolean
function M.is_enabled(buf)
  buf = (buf and buf > 0) and buf or api.nvim_get_current_buf()
  if controller then
    return controller:is_enabled(buf)
  end
  return true
end

---@param buf integer
---@param src string
---@return integer? width
---@return integer? height
function M.known_image_size(buf, src)
  if not controller then return nil, nil end
  return controller:image_size(buf, src)
end

---@param buf? integer
---@param win? integer
function M.render(buf, win)
  buf = (buf and buf > 0) and buf or api.nvim_get_current_buf()
  pending_clears[buf] = nil
  local ctrl = get_controller()
  TableLayout.sync_before_render(buf, ctrl)
  ctrl:render(buf, win)
end

---@param buf? integer
function M.clear(buf)
  buf = (buf and buf > 0) and buf or api.nvim_get_current_buf()
  pending_clears[buf] = nil
  TableLayout.clear(buf)
  if controller then
    controller:clear(buf)
  end
end

---render-markdown 每次更新会先调 on.clear 再同步调 on.render；
---延迟一轮主循环，若未被紧随的 render 抵消（例如切进 Visual 模式彻底停用渲染）才真正释放显存
---@param buf? integer
function M.schedule_clear(buf)
  buf = (buf and buf > 0) and buf or api.nvim_get_current_buf()
  if not controller then return end

  local token = (pending_clears[buf] or 0) + 1
  pending_clears[buf] = token

  vim.schedule(function()
    if pending_clears[buf] == token then
      pending_clears[buf] = nil
      TableLayout.clear(buf)
      if controller then
        controller:clear(buf)
      end
    end
  end)
end

---@param buf? integer
---@return boolean enabled
function M.toggle(buf)
  buf = (buf and buf > 0) and buf or api.nvim_get_current_buf()
  pending_clears[buf] = nil
  local enabled = get_controller():toggle(buf)
  TableLayout.refresh_markdown(buf)
  return enabled
end

---放大当前光标所在 Markdown 行上的图片到 90% 居中浮窗
---@param buf? integer
---@param win? integer
---@return VVImageZoomHandle?
function M.zoom_at_cursor(buf, win)
  return get_controller():zoom_at_cursor(buf, win)
end

return M
