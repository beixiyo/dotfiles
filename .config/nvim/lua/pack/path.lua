-- 启动阶段负责加载 vv-utils，不能反向依赖插件。仅处理 pack 自己的绝对目录
local M = {}

function M.norm(dir)
  return vim.fs.normalize(dir, { win = package.config:sub(1, 1) == '\\' or dir:find('\\', 1, true) ~= nil, expand_env = false })
end

function M.key(dir)
  local normalized = M.norm(dir)
  return package.config:sub(1, 1) == '\\' and normalized:lower() or normalized
end

return M
