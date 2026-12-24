-- 资源测量和阈值归 vv-utils.bigfile；此处只决定 Tree-sitter 启动哪些能力
local api = vim.api
local M = {}

---决定 Tree-sitter 配置如何处理这个 buffer，不修改其文件类型
--- - `normal`：启动高亮，按语言挂 Tree-sitter 缩进，按需安装 parser
--- - `no_indent`：与 normal 相同，但保留语言原有缩进，不挂 Tree-sitter indentexpr
--- - `basic`：只为因大小超限的 .d.ts 使用已安装的 TypeScript parser 着色，不安装、不挂缩进
--- - `nil`：此配置不启动高亮，也不关闭其他调用方已启动的高亮
---@param buf integer buffer 编号
---@return 'normal' | 'no_indent' | 'basic' | nil mode
function M.mode(buf)
  if not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= '' then return end
  local ft = vim.bo[buf].filetype
  if ft == '' or ft == 'yazi' then return end

  local bigfile = require('vv-utils.bigfile')
  local reason, bytes = bigfile.limit_reason(buf)
  if not bytes or reason == 'line_length' then return end

  local limits = bigfile.get_limits()
  if reason == 'size' then
    if bytes <= limits.extended_size and (ft == 'typescript' or ft == 'bigfile')
        and api.nvim_buf_get_name(buf):match('%.d%.ts$') then
      return 'basic'
    end
    return
  end

  if ft == 'bigfile' then return end
  return bytes <= limits.soft_size and 'normal' or 'no_indent'
end

return M
