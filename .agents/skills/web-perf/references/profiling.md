# 自动化性能归因（Chunk 源码 + Trace + 瀑布）

排查首屏慢时，优先写最小脚本跑真实生产构建拿数据

## 1. 查「首屏前 Top Chunk 里到底装了谁」

光看构建分析图只能看到所有产物，看不出哪些真的在首屏被下载了。把构建态和运行态两份数据拼一起：

1. **构建态提源码占比**：生产构建临时开 `--sourcemap hidden`，扫产物里的 `*.js.map`，读 `sources` 和 `sourcesContent` 按 `node_modules/<包名>` 或源码目录统计字节占比，提完删掉 `.map`
2. **运行态拿首屏实际加载文件**：页面到首屏里程碑时，读 `performance.getEntriesByType('resource')`（或监听网络响应），只留 `startTime <= 首屏时间` 的 `.js` 请求，记录 `startTime`、压缩体积和解压体积
3. **按文件名合并**：直接看到首屏前最大的几个 chunk 分别是谁、谁拉进来的、`t < 30ms` 入口第一波下的还是路由跳转后才下的

## 2. 用 Playwright + CDP 抓主线程和请求瀑布

Playwright 通过 `const cdp = await page.context().newCDPSession(page)` 就能调到 Chrome DevTools 底层所有能力：

- **抓完整 Trace（长任务 / JS 执行 / 样式布局）**：
  - 打开页面前调 `cdp.send('Tracing.start', { categories: 'devtools.timeline,v8.execute,blink.user_timing,toplevel', transferMode: 'ReturnAsStream' })`
  - 首屏完成后 `Tracing.end` 并循环 `IO.read` 拿到 `trace.json`（可直接拖进 Chrome DevTools 看火焰图）
  - 脚本统计时注意 Chromium 实际事件名会随加载方式和版本变化：ESM 顶层执行常落在 `v8.evaluateModule`，回调执行落在 `FunctionCall`，传统脚本落在 `EvaluateScript`；主线程顶层长任务在 `toplevel` 类下常见为 `ThreadControllerImpl::RunTask`（或 `RunTask`），统计前先看样本里 `dur > 50ms` 的实际事件名，别硬编码单一名称
- **用 `playwright-cli` 时的注意点**：`playwright-cli tracing-start` 录的是 Playwright Inspector `.zip`，不是 Chrome Trace JSON；要走上面的 CDP 接口可用 `playwright-cli --raw run-code --filename=...`，但注意它运行在隔离 `vm` 沙箱里（无 `node:fs` / `setTimeout` / `Buffer`），需纯内存解析后直接 `return` 结果输出到 stdout
- **抓轻量首帧与长任务**：用 `page.addInitScript` 在首字节前注入 `PerformanceObserver`（监听 `paint`、`largest-contentful-paint`、`longtask`），比从 Trace 里人工匹配长任务事件名更稳定
- **抓请求瀑布**：`Network.enable` 监听 `requestWillBeSent` / `responseReceived` / `loadingFinished`，看接口有没有重复发、串行等，或者被 JS 同步执行挤晚
- **模拟弱网和低配机器**：`Network.emulateNetworkConditions` + `Emulation.setCPUThrottlingRate`，区分慢在下载还是慢在 JS 执行与渲染

## 3. 什么时候换纯 CDP

- **临时排查 / 跨项目一次性脚本**：直接用 Playwright + `newCDPSession` 最快
- **长期防噪 Benchmark 或测 Electron 桌面端**：改用纯 CDP（如 `--remote-debugging-pipe`）更干净，避免 Playwright 附着脚本引入额外耗时或隐藏窗口副作用
