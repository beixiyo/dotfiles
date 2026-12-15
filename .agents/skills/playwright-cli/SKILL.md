---
name: playwright-cli
description: >-
  用 playwright-cli 操作网页、复现和验证交互、检查控制台与网络、截图取证，或生成、调试 Playwright 测试；
  用户要在网页上圈选批注、演示操作生成代码、录屏或调用网页提供的 WebMCP 工具时使用；
  用户要操作自己的 Chrome、Edge 标签页或复用浏览器登录态时，优先通过 Playwright 扩展接入；
  也用于通过 CDP 接入 Electron 应用的渲染页面或已开启远程调试的 Chromium 浏览器
---

## 先选会话

- **用户的 Chrome / Edge**：优先[通过扩展接入](references/session-management.md#通过扩展接入)，无需开启远程调试
- **操作 Electron 窗口或用户指定的调试端点**：[通过 CDP 接入](references/session-management.md#通过-cdp-接入)。另开浏览器访问同一网址不能验证 Electron 的预加载脚本或应用内状态
- **调试已有测试**：[接入测试运行器的会话](references/playwright-tests.md)，保留初始化状态
- **独立浏览器验证**：先看 `playwright-cli list`。同一任务在同一工作目录复用会话和登录态，已打开的会话用 `goto` 导航，不重复 `open`
- `open` 必带 `--persistent` 或 `--profile=<专用目录>`。并行任务分开会话和目录
- 会话命令显式带 `-s=会话名`（下例用 `notes-check`），或在同一 shell 中设置 `PLAYWRIGHT_CLI_SESSION`

## 操作与验证

```bash
playwright-cli -s=notes-check open http://localhost:3000 --persistent
playwright-cli -s=notes-check snapshot
# 大页面优先搜索，或只看某个区域
playwright-cli -s=notes-check find 'Save' --max-results=5
playwright-cli -s=notes-check snapshot 'main' --depth=3
```

`ref` 取自最新快照，可能是 `e4` 或 `f1e4`。操作后先读返回的增量，无法确认目标时再补局部快照。输出只有路径时读取对应文件

```bash
playwright-cli -s=notes-check fill e4 'test-note'
playwright-cli -s=notes-check click e5

# 按需检查页面、日志和请求
playwright-cli -s=notes-check --raw eval 'document.title'
playwright-cli -s=notes-check console error
playwright-cli -s=notes-check requests
# 默认列表可能省略成功的页面导航，包括普通表单提交
playwright-cli -s=notes-check requests --static
playwright-cli -s=notes-check screenshot --filename=after.png
```

结束或失败时，`attach` 接入的会话用 `detach` 保留用户标签页；只对本任务 `open` 的会话执行 `close`，不做全局清理

## 按需查阅

参数以本机 `playwright-cli --help <命令>` 为准

- **让用户指出问题或演示流程**：[圈选批注、元素高亮、录操作生成代码](references/interaction.md)。只想看过程则用[视频、光标与动作标注](references/video-recording.md)
- **操作页面或提取数据**：[命令速查](references/commands.md)涵盖定位器、局部快照与坐标、鼠标键盘、弹窗、上传拖放、截图、PDF、结构化输出和 WebMCP
- **验证显示差异**：[设备、浏览器与媒体模拟](references/commands.md#设备与显示环境) · [读取元素属性和样式](references/element-attributes.md)
- **验证不同身份**：[多账号隔离与会话复用](references/session-management.md) · [Cookie、存储与登录态迁移](references/storage-state.md)
- **排查接口和时序**：[请求详情、跨导航日志和追踪](references/tracing.md) · [模拟响应、断网、慢请求](references/request-mocking.md)
- **超出单条命令的操作**：[运行代码、iframe、下载、权限](references/running-code.md) · [生成与修复测试](references/test-generation.md)
