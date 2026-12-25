# 录制浏览器操作

要生成代码用[操作录制](interaction.md#把用户操作录成代码)，要关联请求用[追踪](tracing.md)。页面录像不包含 Electron 原生窗口边框、系统菜单或其他应用

## 录制一段操作

```bash
playwright-cli -s=notes-video open --persistent
playwright-cli -s=notes-video resize 1280 800
# 必须显式指定 --size 与视口一致；省略 --size 会被默认缩进 800×800（桌面页 12–14px 小字会发糊）
playwright-cli -s=notes-video video-start demo.mp4 --size=1280x800 --fps=30 --cursor
playwright-cli -s=notes-video video-chapter '保存笔记' --description='填写标题并提交' --duration=2000
playwright-cli -s=notes-video goto http://localhost:3000/notes
playwright-cli -s=notes-video snapshot
playwright-cli -s=notes-video video-show-actions --duration=600 --position=top-right --highlight-style='outline: 2px solid #2563eb'
playwright-cli -s=notes-video fill e4 'test-note'
playwright-cli -s=notes-video click e5
playwright-cli -s=notes-video video-hide-actions
playwright-cli -s=notes-video snapshot
playwright-cli -s=notes-video video-stop
playwright-cli -s=notes-video close
```

- **清晰度硬约束**：`video-start` 不传 `--size` 时会把画面按比例缩进 `800×800`（如 `1512×982` 会掉到 `800×450`）。UI 验收/取证录屏必须显式传 `--size=<视口宽>x<视口高>`，非扩展 Chromium 会话直接录 `.mp4`，避免先录 `.webm` 再用 ffmpeg 二次有损转码；录完用 `ffprobe` 核对输出宽高并抽 1 帧含小字的画面确认清晰
- 中断时也要先 `video-stop` 再关闭会话。分享前检查账号和令牌。重复录制用[脚本](running-code.md)和稳定定位器，不重放旧 `ref`

## 光标与动作标注

- `--cursor` 会放慢操作，排查耗时或竞态时关闭。`--fps=60` 是目标帧率，不保证每秒有 60 张不同的画面
- `video-show-actions` 作用于后续 CLI 操作。用 `--highlight-style` 设置目标框、`--point-style` 设置点击位置、`--title-style` 设置动作标题。只想临时向用户指认一个元素用 `highlight`

## 脚本控制动作标注与字幕

在 `video-start` 和 `video-stop` 之间用 [run-code](running-code.md) 执行。字幕 HTML 只用自编的静态内容，不直接拼入页面文本

```js
async page => {
  const cast = page.screencast
  const label = await cast.showOverlay(`
    <div style="position:absolute;left:16px;bottom:16px;background:#111;color:white;padding:8px">
      第一步：填写标题
    </div>
  `)
  try {
    await cast.showActions({
      cursor: 'pointer',
      duration: 600,
      position: 'top-right',
      style: {
        highlight: 'outline: 2px solid #2563eb',
        point: 'width: 12px; height: 12px; background: red; border-radius: 50%',
        title: 'font-size: 16px',
      },
    })
    const title = page.getByRole('textbox', { name: 'Title' })
    await title.click()
    await title.pressSequentially('test-note', { delay: 60 })
  }
  finally {
    await cast.hideActions()
    await label.dispose()
  }
}
```

- `showActions()` / `hideActions()` 控制后续动作标注。点击标记默认没有尺寸，需自行设置大小
- `hideOverlays()` / `showOverlays()` 临时隐藏和恢复全部叠层。只移除一个标注用它返回的 `dispose()`
- 只显示一段时间可给 `showOverlay` 传第二个参数 `{ duration: 1500 }`。要让标注贴着元素，先读 `locator.boundingBox()`，元素不可见时可能返回 `null`；滚动或布局变化后重新测量

## 格式与依赖

[CLI 0.1.26](https://github.com/microsoft/playwright-cli/releases/tag/v0.1.26) 的默认格式取决于会话类型：

| 会话 | 省略文件名时 | 如何选择 |
| --- | --- | --- |
| Chromium，非扩展接入 | MP4 / AV1 | 使用浏览器内置编码器，无需 FFmpeg；传 `demo.webm` 可改用 WebM / VP9 |
| Firefox、WebKit | WebM / VP9 | 用 `demo.webm`，不支持 Chromium 的 MP4 录制路径 |
| Playwright 扩展接入 | WebM / VP9 | 即使宿主是 Chrome 或 Edge，也不要套用普通 Chromium 的默认值 |

WebM 录制报缺少 FFmpeg 时，按报错路径检查 Playwright 缓存。系统 `ffmpeg` 或旧版缓存不能替代匹配版本。确认允许安装后执行 `playwright-cli install-browser ffmpeg`，或在非扩展 Chromium 会话中直接录 MP4
