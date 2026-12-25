# 运行与调试 Playwright 测试

`playwright test` 依赖项目安装的测试运行器，不能用全局 `playwright-cli` 代替

## 先复现失败

优先用项目脚本保留环境变量、服务和登录准备。直接运行时先查本地参数，不为调试升级或初始化项目

```bash
npx --no-install playwright test --help
# 换成实际文件；只跑一个用例时可追加 -g '用例名'
PLAYWRIGHT_HTML_OPEN=never npx --no-install playwright test tests/notes.spec.ts
```

## 接入暂停中的测试

项目版本支持 `--debug=cli` 时，在后台运行并保留输出和进程句柄：

```bash
PLAYWRIGHT_HTML_OPEN=never npx --no-install playwright test tests/notes.spec.ts --debug=cli
```

从 `Debugging Instructions` 读取本次会话名，替换下例所有 `tw-abcdef`。没有会话名时先看启动错误，不要猜端口或另起浏览器

```bash
playwright-cli attach tw-abcdef
playwright-cli -s=tw-abcdef step-over
playwright-cli -s=tw-abcdef snapshot
playwright-cli -s=tw-abcdef resume
```

测试可能停在导航前，空白页不一定是故障。用 `step-over` 执行到失败动作前，核对定位、数据和请求

手动操作会改变测试状态。确认调试进程退出后，去掉 `--debug=cli` 重跑原用例。参见[生成与修复测试](test-generation.md)
