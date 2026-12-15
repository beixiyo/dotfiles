# 操作与网络追踪

## 从请求定位问题

按行首编号取请求详情：`5. [GET] … => [200] OK` 的编号是 `5`，不是 `200`

```bash
playwright-cli -s=notes-check requests --filter='/api/notes'
playwright-cli -s=notes-check response-body 5
playwright-cli -s=notes-check request-body 5
# 需要完整的耗时、请求头、响应头和正文时再用
playwright-cli -s=notes-check request 5
```

- 只看头部用 `request-headers 5` 或 `response-headers 5`。注意 Cookie、授权头和正文里的个人信息，不原样转发
- 跳转前先取正文。`requests --all` 和 `console error --all` 可跨导航查记录，但旧响应的正文可能已不可取，空输出不代表服务端返回空内容
- 缺少页面导航、图片或脚本时加 `--static`。标有 `(service worker)` 的请求来自后台脚本，不要和页面直接发出的请求混为一谈
- 需要隐藏 URL 中的登录参数时，可在项目 `.playwright/cli.config.json` 顶层配置 `"redactUrlParams": ["code", "access_token"]`。这只处理命令输出中的对应参数，不替代截图、日志和录制文件的脱敏

## 追踪一系列操作

要把点击、请求和页面变化串起来，在操作前启动追踪。要包含首次导航，先开空白页，启动追踪后再 `goto`

```bash
playwright-cli -s=notes-check open --persistent
playwright-cli -s=notes-check tracing-start
playwright-cli -s=notes-check goto http://localhost:3000
# 按最新快照复现问题，失败也要停止录制
playwright-cli -s=notes-check tracing-stop
playwright-cli -s=notes-check close
```

追踪路径见命令输出。若文件分开存储：

- `.trace`：查失败动作、时间和页面快照
- `.network`：对照请求、状态和耗时
- `resources/`：追踪引用的资源，与日志一起保留

录制会增加开销，不能直接把录制时的耗时当性能基线。追踪可能含页面数据和请求凭据，分享前检查敏感内容；不批量清理其他任务留下的文件
