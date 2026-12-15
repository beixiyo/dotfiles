# 让用户指出问题或演示流程

| 用户想做什么 | 用什么 |
| --- | --- |
| 在页面上圈出要改的地方、写反馈 | `show --annotate` |
| 确认 Agent 正要操作的是哪个元素 | `highlight` |
| 亲自演示一次，让 Agent 拿到可复用的操作代码 | `recording-start` / `recording-stop` |
| 看操作过程、动效或闪烁 | [录制视频](video-recording.md)，不是录制代码 |

复用用户登录态见[会话说明](session-management.md)；新开交互窗口用 `playwright-cli -s=notes-review open http://localhost:3000 --persistent --headed`

## 圈选与批注

将页面停在目标状态，请用户在 Dashboard 框选、写备注后点 **Submit**

```bash
playwright-cli -s=notes-review show --annotate
```

命令会等待提交，放到能保留输出的后台任务中运行。期间不要改动页面。返回内容包括反馈、选框坐标、标注图片和页面快照。关窗或未提交不表示同意修改

## 高亮一个元素

```bash
playwright-cli -s=notes-review snapshot
# 等用户看过高亮后再撤销
playwright-cli -s=notes-review highlight e5 --style='outline: 3px dashed red'
playwright-cli -s=notes-review highlight e5 --hide
```

## 把用户操作录成代码

先确认用户要演示的范围，用测试数据代替密码、令牌和个人信息。开始后把控制权交给用户，不要同时操作页面

```bash
playwright-cli -s=notes-review recording-start
```

用户说演示完成或要求中止时，用同一会话停录：

```bash
playwright-cli -s=notes-review recording-stop
```

录制结果不含断言。去掉敏感信息与无关步骤，再按[生成测试](test-generation.md)补断言。没有录到动作时先核对会话
