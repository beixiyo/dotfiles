-- 修复 inotify watch 配额耗尽
--
-- ~ 本身是 dotfiles 仓库,在 ~ 下开文件时 LSP 工作区根会落到 $HOME
-- Neovim 的 LSP 文件监听(:h inotify-limitations)会对工作区根跑
-- `inotifywait --recursive`,于是递归监听 ~/.npm ~/.cache ~/.cargo 等
-- 十几万个目录,瞬间吃满 inotify watch 配额 → "inotify(7) limit reached"
-- 这里只掐掉「工作区根 == 家目录」这一病态情况,真实项目(~/code/*)有自己的
-- 根,文件监听照常工作
--
--   Neovim 0.12:  _watchfunc(base_dir: string, opts, callback)
--   Neovim 0.13+: _watchfunc(rules: vim._watch.Rule[], opts, callback)

local Path = require('vv-utils.path')
local M = {}

local function noop() end

---@param home string
---@param path unknown
---@return boolean
local function is_home(home, path)
  return type(path) == 'string' and Path.key(path) == home
end

function M.setup()
  local raw_home = vim.uv.os_homedir()
  if not raw_home then return end

  local wf = require('vim.lsp._watchfiles')
  local orig_watchfunc = wf._watchfunc
  local home = Path.key(raw_home)

  wf._watchfunc = function(path_or_rules, opts, callback)
    if type(path_or_rules) == 'string' then
      if is_home(home, path_or_rules) then
        return noop
      end
      return orig_watchfunc(path_or_rules, opts, callback)
    end

    if type(path_or_rules) == 'table' then
      local filtered = {}
      for _, rule in ipairs(path_or_rules) do
        if not (type(rule) == 'table' and is_home(home, rule.path)) then
          filtered[#filtered + 1] = rule
        end
      end
      if #filtered == 0 then
        return noop
      end
      return orig_watchfunc(filtered, opts, callback)
    end

    return orig_watchfunc(path_or_rules, opts, callback)
  end
end

return M
