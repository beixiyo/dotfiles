-- vv-git.nvim — git 多功能 TUI（当前含 diff 双栏视图，后续扩展 log/branch/blame 等）

-- 快照不接收 LspAttach；位置查询只预览，确认后再离开 Git 工作区
local function preview(method)
  return function(context) require('plugins.specs.code.lsp.revision').query(context, method) end
end

---@type PackSpec
return {
  desc = 'VSCode 风格 Git 面板',
  url = 'beixiyo/vv-git.nvim',
  main = 'vv-git',
  dependencies = { 'beixiyo/vv-utils.nvim', 'beixiyo/vv-icons.nvim' },

  cmd = {
    'VVGit',
    'VVGitClose',
    'VVGitToggle',
    'VVGitTogglePanel',
    'VVGitRefresh',
    'VVGitCompare',
    'VVGitCompareRef',
    'VVGitCompareRefs',
    'VVGitCompareFile',
    'VVGitCompareStop',
    'VVGitCommitShow',
    'VVGitWorktree',
    'VVGitPublish',
    'VVGitShow',
    'VVGitSubrepoDepth',
    'VVGitLoad',
  },
  keys = function()
    local icons = require('vv-icons')
    return {
      { '<leader>gd', '<cmd>VVGitToggle<cr>', desc = icons.git_diff .. ' vv-git' },
      { '<leader>gH', '<cmd>VVGitCompare<cr>', desc = icons.git_diff .. ' Compare HEAD with commit' },
      { '<leader>gc', '<cmd>VVGitCommitShow<cr>', desc = icons.git_diff .. ' Show commit diff' },
    }
  end,

  ---@type VVGitOpts
  opts = {
    before_open = function()
      local explorer = package.loaded['vv-explorer']
      if not explorer then
        return
      end
      return explorer.suspend()
    end,
    fold_unchanged = false,
    fold_staged = true, -- 打开面板时默认折叠 Staged Changes section（仅此一层）
    diff_ratio = { 4.5, 5.5 },
    diff_nowrap = false,
    mappings = {
      -- t：在光标节点目录开/切换浮动终端（目录用自身，文件用父目录），cwd 跟随光标
      ['t'] = function()
        local dir = require('vv-git').get_node_dir()
        if not dir then
          return
        end
        require('tools.term').open_at(dir)
      end,
    },
    revision_mappings = {
      gp = preview('auto'),
      gd = preview('definition'),
      gD = preview('declaration'),
      gri = preview('implementation'),
      grt = preview('type_definition'),
      grr = preview('references'),
      K = function(context)
        require('plugins.specs.code.lsp.hover').toggle_revision(context)
      end,
    },
  },
}
