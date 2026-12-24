-- 以指定路径为范围启动 fff（供 vv-explorer 等调用方使用）
-- 仅通过 glob 限定范围，不切换索引根，也不把无法表达的多选降级成首项搜索
local Path = require('vv-utils.path')
local Query = require('plugins.specs.tools.fff.query')

local M = {}

---@param paths string[]
---@param kind 'live_grep'|'find_files'
local function launch(paths, kind)
  if #paths == 0 then return end
  local ok, fff = pcall(require, 'fff')
  if not ok then
    vim.notify('fff is not enabled', vim.log.levels.WARN)
    return
  end

  local root = vim.uv.cwd() or vim.fn.getcwd()
  local glob = Query.scope_glob(paths, root)
  if not glob then
    vim.notify('fff: cannot restrict search to these paths (outside root, whitespace or glob characters)', vim.log.levels.WARN)
    return
  end
  local label = #paths == 1 and (Path.relative(root, paths[1]) or paths[1]) or (#paths .. ' paths')

  local opts = {
    title = (kind == 'live_grep' and 'Search / ' or 'Files / ') .. label,
    query = glob ~= '' and glob .. ' ' or nil,
    renderer = kind == 'live_grep' and require('plugins.specs.tools.fff.grep_renderer') or nil,
  }
  if vim.bo.filetype == 'vv-explorer' then
    -- 目录属性页是 nofile，fff 默认会跳过它并在锁定的树窗下另开 split
    opts.select = {
      select_window = function(_, action)
        if action ~= 'tab' then return require('vv-explorer').prepare_open() end
      end,
    }
  end
  fff[kind](opts)
end

--- 在给定路径（目录或文件，可多个）范围内 live grep
---@param paths string[] 绝对路径
function M.live_grep(paths) launch(paths, 'live_grep') end

--- 在给定路径范围内查找文件
---@param paths string[] 绝对路径
function M.find_files(paths) launch(paths, 'find_files') end

return M
