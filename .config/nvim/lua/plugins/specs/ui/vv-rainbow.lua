---@type PackSpec
return {
  desc = '按视口绘制嵌套括号颜色',
  url = 'beixiyo/vv-rainbow.nvim',
  main = 'vv-rainbow',
  dependencies = { 'beixiyo/vv-utils.nvim' },
  -- 从空会话直接打开 VVGit 时，首个源码可能是只有 FileType 事件的 revision scratch
  event = 'FileType',
  cmd = { 'VVRainbowEnable', 'VVRainbowDisable', 'VVRainbowToggle' },
  ---@type VVRainbowOpts
  opts = {
    -- 中档源码只降级缩进；快照也遵守与普通文件相同的大小、行长保护
    condition = function(buf) return not require('vv-utils.bigfile').is_big(buf) end,
  },
}
