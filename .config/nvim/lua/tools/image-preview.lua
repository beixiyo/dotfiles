-- SVG / 图片预览入口：支持当前编辑中的 SVG Buffer（含未保存修改）、Markdown 光标图片与源码光标路径

local Path = require('vv-utils.path')
local api = vim.api

local M = {}

---@param raw string
---@param buf integer
---@return string?
local function resolve_candidate(raw, buf)
  if raw == '' then return nil end
  if raw:find('^https?://') or raw:find('^data:image/') or raw:find('^file://') then
    return raw
  end

  local expanded = raw:match('^~[/\\]') and Path.resolve(vim.uv.os_homedir() or '~', raw:sub(3)) or raw
  if not Path.is_absolute(expanded) then
    local buf_name = api.nvim_buf_get_name(buf)
    if buf_name ~= '' then
      local rel_to_buf = Path.resolve(vim.fs.dirname(buf_name), expanded)
      if vim.fn.filereadable(rel_to_buf) == 1 then
        return rel_to_buf
      end
    end
  end

  local abs = Path.resolve(Path.get_cwd(), expanded)
  if vim.fn.filereadable(abs) == 1 then
    return abs
  end
  return nil
end

---@param opts? { src?: string, buf?: integer }
---@return VVImageZoomHandle?
function M.open(opts)
  opts = opts or {}
  local Image = require('vv-utils.image')
  local buf = (opts.buf and api.nvim_buf_is_valid(opts.buf)) and opts.buf or api.nvim_get_current_buf()

  if type(opts.src) == 'string' and vim.trim(opts.src) ~= '' then
    local target = resolve_candidate(vim.trim(opts.src), buf)
    if not target then
      vim.notify('VVImagePreview: file not found: ' .. opts.src, vim.log.levels.WARN)
      return nil
    end
    return Image.zoom({ src = target })
  end

  local ft = vim.bo[buf].filetype
  local buf_name = api.nvim_buf_get_name(buf)
  local is_svg_buf = ft == 'svg' or (buf_name ~= '' and buf_name:lower():find('%.svg$') ~= nil)

  -- 1. 当前是 SVG 源码 Buffer：未修改时直接读原路径复用缓存，有未保存改动或无名草稿时写临时 .svg 实时预览
  if is_svg_buf then
    if not vim.bo[buf].modified and buf_name ~= '' and vim.fn.filereadable(buf_name) == 1 then
      return Image.zoom({ src = buf_name })
    end

    local tmp_svg = vim.fn.tempname() .. '.svg'
    local ok, write_err = pcall(vim.fn.writefile, api.nvim_buf_get_lines(buf, 0, -1, false), tmp_svg)
    if not ok then
      pcall(vim.uv.fs_unlink, tmp_svg)
      vim.notify('VVImagePreview: failed to write temporary SVG: ' .. tostring(write_err), vim.log.levels.ERROR)
      return nil
    end
    local label = buf_name ~= '' and (vim.fs.basename(buf_name) .. ' [modified]') or 'Unsaved SVG'
    return Image.zoom({
      src = tmp_svg,
      title = label,
      on_close = function()
        pcall(vim.uv.fs_unlink, tmp_svg)
      end,
    })
  end

  -- 2. Markdown Buffer：优先放大当前光标行上的内联图片
  if ft == 'markdown' then
    local ok_md, md_img = pcall(require, 'plugins.specs.code.render-markdown.image')
    if ok_md then
      local handle = md_img.zoom_at_cursor(buf)
      if handle then return handle end
    end
  end

  -- 3. 当前 Buffer 本身对应磁盘上的图片文件
  if buf_name ~= '' and vim.fn.filereadable(buf_name) == 1 and Image.inspect(buf_name) ~= nil then
    return Image.zoom({ src = buf_name })
  end

  -- 4. 源码中光标下的相对/绝对图片路径或 URL（如 import icon from './logo.svg'）
  local cfile = resolve_candidate(vim.fn.expand('<cfile>'), buf)
  if cfile and (cfile:find('^https?://') or cfile:find('^data:image/') or Image.inspect(cfile) ~= nil) then
    return Image.zoom({ src = cfile })
  end

  vim.notify('VVImagePreview: current buffer or cursor target is not a supported image', vim.log.levels.WARN)
  return nil
end

return M
