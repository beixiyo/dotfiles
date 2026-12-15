# 登录态与存储

日常复用登录态用[持久化会话](session-management.md)。登录失效时检查目标站点、账号、会话和过期时间，不先清空用户数据

## 读取单个键

```bash
playwright-cli -s=notes-check localstorage-get theme
playwright-cli -s=notes-check sessionstorage-get theme
playwright-cli -s=notes-check cookie-get theme
```

## 只修改测试数据

只在隔离的测试会话中模拟写入。验证应用保存行为时，不直接写入预期值

- **Cookie**：同名 Cookie 按域名和路径区分。用 `cookie-list --domain=localhost --path=/` 核对范围，`cookie-set theme dark --path=/` 设置，`cookie-delete theme --domain=localhost --path=/` 精确移除
- **页面存储**：`localstorage-set theme dark`、`localstorage-delete theme` 操作单个键；标签页内的数据改用 `sessionstorage-set`、`sessionstorage-delete`。用 `eval 'Object.keys(localStorage)'` 只列键名，避免把所有值带进上下文
- **IndexedDB**：页面状态不在上述位置时，可用 `eval 'async () => (await indexedDB.databases()).map(db => db.name)'` 查看库名。不要为排查登录问题删除整个数据库

## 设置 Cookie 属性

在独立 HTTPS 测试站点上使用测试数据：

```bash
playwright-cli -s=notes-check cookie-set theme dark --domain=example.com --path=/ --httpOnly --secure --sameSite=Lax --expires=1893456000
```

- `--httpOnly` 禁止页面脚本通过 `document.cookie` 读取，不代表浏览器不会发送。用 `cookie-get` 核对属性，再看实际请求
- `--secure` 限制在安全连接上发送。`--sameSite` 可选 `Strict`、`Lax`、`None`，跨站测试使用 `None` 时还需 `--secure`，且浏览器策略仍可能限制第三方 Cookie
- `--expires` 用 Unix 时间戳（秒）。浏览器可能缩短有效期（Chrome 实测上限约 400 天）。验证时用 `run-code` 从 `page.context().cookies(page.url())` 提取目标 Cookie 的实际 `expires`，不要输出整组 Cookie

## 列出与清空存储

列表包含值，可能暴露凭据，优先查单个键。仅在用户明确要求重置独立测试环境时清空，先核对标签页和来源

| 命令 | 影响范围 |
| --- | --- |
| `localstorage-list` / `localstorage-clear` | 当前上下文中同来源的标签页共享 |
| `sessionstorage-list` / `sessionstorage-clear` | 仅当前标签页的当前来源 |
| `cookie-clear` | 当前上下文的所有站点。只移除一个用 `cookie-delete` |

## 仅在需要迁移状态时导出

状态文件可能包含可直接登录的 cookie 和令牌。先确认允许在两个测试会话间共享身份，使用权限受限的临时目录，不提交、不上传、不回显内容。导入会影响目标会话现有状态，不要在日常 profile 上试验

```bash
set -euo pipefail
# notes-source 已登录，notes-target 是独立测试会话
state_dir=$(mktemp -d "${TMPDIR:-/tmp}/pw-state.XXXXXXXX")
playwright-cli -s=notes-source state-save "$state_dir/auth.json"
playwright-cli -s=notes-target open --persistent
playwright-cli -s=notes-target state-load "$state_dir/auth.json"
playwright-cli -s=notes-target goto http://localhost:3000
playwright-cli -s=notes-target snapshot
playwright-cli -s=notes-target close
```

这不是完整浏览器备份，不要假设会恢复标签页或 `sessionStorage`。用目标页面显示的身份验证结果，结束后按授权处理临时凭据和导入了登录态的测试 profile
