## 模块拆分

- `window.luau` / `host.luau` 只做注册与事件分发，业务逻辑按职责拆到 `lib/*.luau`
- 宿主辅助脚本（Neovim Lua、Bun TS 等）放独立文件，不在 Luau 里拼大段脚本

## 远程与跨半边

- 涉及宿主进程、文件系统或完整 scrollback 时，通过 `cx.hosts:send()` 委托 `host.luau` 就地执行；不在 `window.luau` 假设窗格在本机
- `window.luau` 的远端窗格 ID 带 host tag 打包（`>= 2^52`），不能原样传给远端 `tern` CLI；远端 `host.luau` 配合 `--window ev.window` 用 `@focused` 解析（需要锁定目标时用 `tern process --json` 返回的原生 `pane` 字段）
- 远端程序控制布局优先看官方 `tern` CLI（`focus`/`split`/`pip`/`park` 经 `SwapLayout` 同步）；仅在无官方事件且须触发客户端 `window.luau` 私有逻辑（如浮窗保活、`resize`）时，才以带内 `OSC 2` 作为受控兜底——`title` 事件溢出时可被合并或丢弃，接收端必须校验 `cx.session:focused() == ev.pane` 并按 `seq` 去重，对端未装插件时自动降级
- 本机低频一次性控制可用 `tern ctl`（仅限本机，`plugins run` 带 ~450ms settle）；本机高频或需要精确返回值（如连续 `resize` / 边缘 `move`）时，由 `window.luau` 托管本机 Unix socket RPC 桥（~1–2ms），跨机再走上述 `tern` CLI / `OSC 2`

## 实测避坑

- 反引号键位写 `"ctrl+\`"`（勿写 `ctrl+grave`）；前缀序列用原生 `>`
- `cx.layout:float(..., { focus = true })` 后紧跟 `cx.layout:focus(pane)`
- 识别前台进程用异步 `tern process <target> --json`，勿信 `pane.at_prompt` 或 `pane.program`
- `window.luau` 兼容多端，本地命令/路径前检查 `tern.runtime.os`；macOS 勿设 `TERN_CONFIG_DIR`
- 严禁读取或跟踪 `host_key_v2`、`web-token`、`pair_offers`、`daemon.state` 等密钥与运行时文件

## 验证

- `tern plugin test <dir>`（双主题 0 warning）
- `tern plugin reload --json`（`status: "ready"`、`problems: []`；改 `settings.json` 另跑 `reload_config`）
- 布局与 `OSC 2` 改动用隔离 `tern serve --control` + `plugins load` 实测；远程路径跨机复验
