# 会话、持久化与接入已有应用

`-s` 选择会话，`--persistent` 或 `--profile` 保留浏览器数据。不同会话同时打开同一 profile 会争用目录锁

## 并行验证两个身份

临时切换账号用隔离标签页。并行控制页面或重启后要保留各自登录态时，分开会话和持久化目录

```bash
playwright-cli -s=notes-check tab-new http://localhost:3000 --isolated-context=reader
playwright-cli -s=notes-check tab-list
# 按 tab-list 的编号切回原页面
playwright-cli -s=notes-check tab-select 0
```

普通标签页不会隔离账号。同名隔离上下文中的标签页共享 Cookie 和本地存储

```bash
# 两个独立持久化会话
playwright-cli -s=notes-owner open http://localhost:3000 --persistent
playwright-cli -s=notes-reader open http://localhost:3000 --persistent
```

跨工作目录复用登录态时指定同一自动化专用目录，例如 `playwright-cli -s=notes-owner open http://localhost:3000 --profile="$HOME/.local/share/playwright-profiles/notes-owner"`。不要指向日常浏览器目录

同一 shell 可用 `export PLAYWRIGHT_CLI_SESSION=notes-owner`。工具调用不一定共享环境变量，不确定时显式传 `-s`

遇到目录锁先查 `playwright-cli list --all`，无法确认归属时另选会话和目录，不清理别人的进程或数据

## 闲置超时与恢复

无头会话默认闲置一小时后关闭。`open --idle-timeout=1800000` 改为 30 分钟（单位毫秒），`0` 禁用超时。`--headed` 和 `attach` 默认不超时；`attach` 显式设置超时后到期只断开连接

提示浏览器未打开时，用 `list` 核对会话名和工作目录，再按原配置 `open` 或 `attach`。未提交的页面数据可能丢失，先核对账号和操作结果，不直接重放提交、付款等动作

## 关闭会话与删除数据

以下清理命令须经用户明确授权，先用 `list --all` 核对归属和影响范围

| 命令 | 作用范围和风险 |
| --- | --- |
| `playwright-cli close-all` | 关闭当前工作区的全部会话。没有独立工作区的目录可能共用全局会话 |
| `playwright-cli kill-all` | 强制终止匹配的 Playwright 后台进程，可能跨工作区并丢失录制。仅用于无法正常关闭的残留进程 |
| `playwright-cli -s=notes-check delete-data` | 停止指定会话，删除 CLI 管理的会话记录和持久化数据，可能丢失登录态。不清理外部 `--profile` 目录 |

`-s` 不能把 `close-all` 或 `kill-all` 限定到单个会话。只清理某个站点的测试数据时，见[存储操作](storage-state.md)

## 通过扩展接入

扩展按浏览器配置文件安装。只能操作用户在连接页选中的标签页和本会话新开的标签页，但共享整个配置文件的登录态

```bash
# 连接 Chrome 默认配置；Edge 改用 --extension=msedge
playwright-cli attach --extension=chrome --session=notes-user
# 用户在连接页选好标签页后，按标题和地址核对目标
playwright-cli -s=notes-user tab-list
playwright-cli -s=notes-user snapshot
playwright-cli -s=notes-user detach
```

- **区分多个任务**：`--session` 也是扩展标签组的标题，接入时可加 `--session-color=blue`。不希望重组用户标签页时用 `--no-tab-group`
- **多个账号或提示找不到扩展**：用 `playwright-cli list --all` 查看各配置文件是否装了扩展，按输出使用对应的接入命令，例如 `playwright-cli attach --cdp="extension://chrome/Profile 1" --session=notes-user`。这里的 `extension://` 仍走扩展。无法确定账号时先问用户，不要逐个尝试
- **找不到目标页面**：请用户在连接页选择目标标签页。若已接入多个页面，用 `tab-select` 选择正确编号再取快照，不要用 `goto` 覆盖用户正在浏览的页面
- **断开连接**：默认只用 `detach`。`detach --close-tabs` 连用户原先选中的标签页也会关闭，仅在用户明确要求关闭整个会话的标签页时使用

## 通过 CDP 接入

CDP 不隔离已有登录态和数据，只接入用户指定或本次测试启动的实例

1. 从项目启动参数、日志或用户提供的信息确认调试地址。Electron 的 `--remote-debugging-port` 对应 Chromium 页面，`--inspect` 是主进程调试端口，不能代替。没有页面调试地址时先确认能否重启测试实例，不擅自重启日常应用或开放端口
2. 已启用远程调试的 Chrome / Edge 也可用 `list --all` 给出的 `--cdp=remote-debugging://chrome` 或 `--cdp=remote-debugging://msedge`。这会接入整个浏览器，不能当作扩展授权失败后的自动替代方案
3. Electron 多个窗口可能对应多个页面。用 `tab-list` 核对标题和地址，切换后重新获取快照

```bash
playwright-cli attach --cdp=http://127.0.0.1:9222 --session=notes-debug
playwright-cli -s=notes-debug tab-list
playwright-cli -s=notes-debug tab-select 1
playwright-cli -s=notes-debug snapshot
playwright-cli -s=notes-debug detach
```

找不到目标时检查实例和窗口是否暴露为页面，不用 `goto` 覆盖其他窗口。原生菜单、系统弹窗、窗口层级和毛玻璃效果不在页面快照里，参见 `native-ui-lab`
