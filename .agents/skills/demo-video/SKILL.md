---
name: demo-video
description: 制作产品演示视频、动画或 GIF 时使用：官网/README 演示动画、前端代码转视频、录制网页或 Web 应用操作、平滑推镜放大、GIF/MP4 压缩与无缝循环；也用于测试取证录屏——录真实界面交互并在画面上显示后端响应耗时、SSE 事件到达时间，给测试报告配视频。先按目标选路线（DOM 剧本动画 / 代码渲染视频 / 录制真实操作 / 纯后期 / 测试取证），按需直接录屏或用脚本生成，交付前抽帧验证
---

# demo-video

## 录制与验证

- 只需录制网页操作时，`playwright-cli` 可直接录成视频。非扩展模式的 Chromium 可用内置编码器录 MP4（AV1），不必逐帧截图合成。格式选择和标注示例见 [Playwright 录屏](../playwright-cli/references/video-recording.md)
- 验证要看最终成片的抽帧，不能只看开发页截图。循环素材对比首尾帧，推镜检查运动中段是否错位

## 选路线

| 目标 | 路线 | 产物 | 详见 |
|---|---|---|---|
| 官网首屏可交互演示，同时要 README GIF | **A. DOM 剧本动画 + 录制** | 网页内实时动画；录成 GIF/MP4 | [dom-demo.md](references/dom-demo.md) |
| 宣传片、带字幕转场的成片、逐帧精确 | **B. 代码渲染视频**（Remotion / Motion Canvas） | MP4 | [routes.md](references/routes.md) · B |
| 展示真实 Web 应用的操作流程 | **C. 录制真实操作**（Playwright 场景脚本）+ 可选后期推镜 | GIF/MP4 | [routes.md](references/routes.md) · C |
| 已有素材只需剪辑、加速、转 GIF | **D. 纯 ffmpeg 后期** | GIF/MP4 | [recording.md](references/recording.md) · ffmpeg 配方 |
| 测试过程录屏，可让人看到后端多久响应 | **E. 测试取证录屏**（playwright-cli 会话 + 网络计时提示条） | WebM + 耗时 JSON | [evidence.md](references/evidence.md) |

判断要点：
- 演示要同时出现在官网（可交互、跟随主题和语言）和 README → A，一份实现两处复用
- 演示的是**真实产品行为**、UI 会持续迭代 → C，免得维护一份模仿品；需要推镜效果再接 B 做后期
- 只需章节卡、操作标注或跟随步骤的短字幕 → 录制时直接叠加；配音、逐帧对齐字幕、复杂转场或多段拼接 → B
- 录屏是测试证据而不是宣传：要显示等待时长、复用已登录会话、给报告出精确耗时，或接口未上线需要 mock → E
- 路线 A 的模拟界面必须对照真实产品源码复刻（文案、颜色、状态流转），凭印象做必然失真

## UI 取证录屏的清晰度

- 页面视口与录制输出尺寸必须分别显式设置，UI 证据默认保留视口原始分辨率，不依赖录制器的自动缩放
- 录后用 `ffprobe` 核对实际尺寸并抽取含小字的关键帧，按报告展示尺寸检查可读性；尺寸不符或文字不清晰就重录，不靠后期放大补救。命令与参数留档见 [evidence.md](references/evidence.md)
- 此约束针对 UI 取证；宣传 GIF 的体积取舍仍按对应路线处理

## 通用录制脚本

`scripts/record.ts`：任意页面或元素 → GIF / MP4。CDP 逐帧抓取（2x 清晰度、真实时间戳）+ ffmpeg 按真实时长合成。在**目标项目目录**运行（需能解析到 `playwright` 或 `@playwright/test`）：

```bash
S=~/.claude/skills/demo-video/scripts/record.ts

# 自动播放的循环动画：页面每轮开始把属性 +1，录一整轮，首尾无缝
bun run $S --url 'http://localhost:5173/?demo=solo' --selector '[data-demo-stage]' --stop loop:data-demo-loop

# 固定时长
bun run $S --url http://localhost:5173 --stop duration:6 --format gif,mp4

# 真实操作：场景脚本默认导出 async ({ page }) => void，跑完即停
bun run $S --url http://localhost:5173 --scenario ./demo.scenario.ts --out docs/demo

# 服务没开时自动启动、录完关闭
bun run $S --url http://localhost:5173 --serve 'pnpm dev' --stop duration:5
```

`--help` 看全部选项。默认 GIF 720px / 12fps / 128 色 / 不抖动，依据见 [recording.md](references/recording.md) 的「GIF 取舍」。项目要长期复用时，在 package.json 加脚本固化参数，而不是复制一份录制器

录制结束会做静止自检：录制区域几乎全程没变时（场景选择器或坐标没命中、页面没渲染、loading 页占用大量时间等典型症状）在结尾打印警告，成片照常输出。看到警告必须抽帧确认，不能直接交付

## 页面侧约定（路线 A / 循环录制）

- 独立录制入口：`?demo=solo` 之类的参数只渲染演示本身，固定宽度，不受导航与首屏布局影响
- 循环边界：每轮开始把 `data-demo-loop` 之类的属性 +1；结尾淡出到与开头相同的画面
- 录制模式忽略视口可见性（IntersectionObserver）与语言自动判定，语言由 URL 参数指定且不写存储

## 交付前检查

- [ ] 成片抽帧看过：开场、关键动作、运动中段、结尾；明暗主题和多语言各至少一张
- [ ] 循环素材首尾帧一致（[recording.md](references/recording.md) 的「无缝循环」）
- [ ] 体积符合用途：README GIF 建议 ≤ 5MB，超了先降 fps，再降颜色数，最后降宽度
- [ ] 窄屏下演示构图不崩（路线 A），开发页无横向溢出
- [ ] 不因 `prefers-reduced-motion` 把官网演示定格成静态：用户会视为降级；需要照顾时只去掉大幅位移，保留播放
- [ ] 告知用户一键复录命令；自动启动的服务已结束，没有残留进程
