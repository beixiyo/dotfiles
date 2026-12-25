# 运行 Playwright 代码

- 读取页面里的 `document`、`window` 或某个元素：用 `eval`，见[读取元素属性](element-attributes.md)
- 需要 `page` 对象时用 `run-code`。它接收函数表达式，支持 `URL`、`fetch` 和定时器，不能依赖 `require`、`process` 或本机模块
- 模拟深色模式、减少动画、打印等已有[专用命令](commands.md#设备与显示环境)

## 在同一页完成多个动作

长函数用文件传入，避免 Shell 展开。`save.js` 只写函数，不加 `export`：

```js
async page => {
  await page.getByRole('textbox', { name: 'Title' }).fill('test-note')
  await page.getByRole('button', { name: 'Save' }).click()
  await page.getByRole('heading', { name: 'Saved' }).waitFor({ state: 'visible' })
  return page.title()
}
```

```bash
playwright-cli -s=notes-check run-code --filename=./save.js
```

等待具体页面状态，不用固定延时或网络空闲代替

## 进入 iframe

主页面能看到嵌入区域却找不到内部按钮时，先用 `page.frames().map(frame => frame.name())` 核对，再从外到内定位

```js
async page => {
  const preview = page.frameLocator('iframe[title="preview"]')
  return await preview.getByRole('heading').innerText()
}
```

## 等待下载

下载和新窗口可能在点击返回前触发，先注册事件再点击。下载使用任务独享目录，避免覆盖已有文件

```js
async page => {
  const pending = page.waitForEvent('download')
  await page.getByRole('link', { name: 'Export' }).click()
  const download = await pending
  await download.saveAs('notes-test.txt')
  return download.suggestedFilename()
}
```

关闭会话前保存下载文件。新窗口用 `page.waitForEvent('popup')` 取得新页面

## 地理位置与权限

只用一次性测试会话。模拟位置影响整个上下文，`clearPermissions()` 会清除该上下文的全部权限覆盖

```js
async page => {
  const context = page.context()
  const origin = new URL(page.url()).origin
  try {
    await context.grantPermissions(['geolocation'], { origin })
    await context.setGeolocation({ latitude: 31.23, longitude: 121.47 })
    await page.getByRole('button', { name: '定位' }).click()
    const city = page.getByTestId('current-city').filter({ hasText: '上海' })
    await city.waitFor({ state: 'visible', timeout: 5000 })
    return await city.innerText()
  }
  finally {
    await context.setGeolocation(null)
    await context.clearPermissions()
  }
}
```

剪贴板权限按浏览器支持情况分别申请 `clipboard-read` 或 `clipboard-write`。浏览器会话隔离不等于系统剪贴板隔离，不读取或覆盖用户的现有内容。条件拦截和慢请求见[模拟请求](request-mocking.md)
