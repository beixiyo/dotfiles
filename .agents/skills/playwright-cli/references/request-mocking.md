# 模拟请求与验证异常状态

仅在独立测试会话中拦截，先用 `requests` 确认地址、`route-list` 检查规则冲突

## 模拟空列表

```bash
# 在触发列表请求之前注册规则
playwright-cli -s=notes-check route '**/api/notes' --body='[]' --content-type=application/json
playwright-cli -s=notes-check route-list
# 重新进入列表页或触发刷新，检查空状态
playwright-cli -s=notes-check snapshot
playwright-cli -s=notes-check unroute '**/api/notes'
```

`**` 可以跨路径层级，`*` 不跨 `/`。模式匹配整个地址，带查询参数的请求不一定命中上例。多个域名使用同一路径时，加上目标来源。给模式加引号，避免 Shell 展开

## 模拟服务不可用和恢复

```bash
playwright-cli -s=notes-check route '**/api/notes' --status=503
# 触发请求，确认返回 503，并检查错误提示和重试入口
playwright-cli -s=notes-check requests
playwright-cli -s=notes-check unroute '**/api/notes'
# 此时再点重试，确认真实请求和列表都恢复
```

## 拦截参数

以下参数接在 `route '**/api/notes'` 后。**`--abort`、`--body`、`--body-file`、`--upstream` 最多选一个**，均可配合 `--resource-type` 筛选资源

| 要验证的场景 | 参数或做法 |
| --- | --- |
| 使用本地样本，只拦截 fetch | `--body-file=notes.json --resource-type=fetch`，文件扩展名决定内容类型 |
| 连接失败而非 HTTP 503 | `--abort` 或 `--abort=timedout`。后者立即模拟超时错误，不会真的等待 |
| 移除请求头 | `--remove-header=x-test-id,x-debug`，多个名称用逗号分隔。只改请求头仍会发出真实请求 |
| 自定义响应头 | `--body='[]' --content-type=application/json --header='X-Test: fixture'`；跨域测试按需加 `--allow-origin=http://localhost:3000` |
| 改用另一个接口返回的内容 | `--upstream=http://127.0.0.1:4000/api/notes`。会发出真实请求，只用于允许接收这些数据的测试服务 |

`--header` 单用时修改请求头，配合 `--body` 或 `--body-file` 时设置模拟响应头。`--remove-header` 只作用于请求，不清除浏览器 Cookie

## 按条件修改真实响应并模拟延迟

按方法分流、局部改写或模拟延迟用 [run-code](running-code.md)。下例假设 GET 返回数组。`route.fetch()` 会请求真实后端，不能用来阻止写入

```js
async page => {
  const pattern = '**/api/notes'
  const handler = async route => {
    if (route.request().method() !== 'GET') return route.fallback()
    const response = await route.fetch()
    if (!response.ok()) return route.fulfill({ response })
    const notes = await response.json()
    await new Promise(resolve => setTimeout(resolve, 800))
    await route.fulfill({ response, json: notes.slice(0, 1) })
  }

  await page.route(pattern, handler)
  try {
    await page.getByRole('button', { name: '刷新' }).click()
    const loading = page.getByRole('status')
    await loading.waitFor({ state: 'visible' })
    await loading.waitFor({ state: 'hidden' })
    return await page.getByRole('listitem').allTextContents()
  }
  finally {
    await page.unroute(pattern, handler)
  }
}
```

要截取加载状态，在等待 `visible` 成功后、等待 `hidden` 之前截图

## 没看到预期变化时

- 用 `route-list` 看命中次数和最近错误。未命中时对照[真实请求](tracing.md)的地址、方法和资源类型
- 没有新请求时，先看应用缓存和 Service Worker。不要为了让模拟命中就清空用户数据
- 失败时也要撤销自己添加的规则。不使用无参数的 `unroute` 清除其他规则，不把模拟结果当作真实后端验证
