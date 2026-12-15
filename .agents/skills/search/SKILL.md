---
name: search
description: 需要查外部资料、找文档、搜公开代码示例或联网检索时使用。根据已知线索选择文档查询、源码搜索、网页抓取或联网搜索
---

## 按已有线索选工具

| 要查什么 | 入口 |
| --- | --- |
| 已知库、框架、SDK 或 CLI 的用法 | `context7-mcp`：先解析库名取得 ID，再查文档。指定项目版本，核对返回的实际版本；对不上时查对应版本源码 |
| 指定仓库的文件、提交、发布、Issue、PR 或讨论 | `github` Skill（`gh`）。不确定仓库名时先用 `gh search repos` |
| 跨仓库找真实代码用法 | `gh-grep-mcp`：按代码片段或正则搜，不用自然语言描述。跨行匹配可用 `(?s)useEffect\(.*?removeEventListener`，开启 `useRegexp` 并按语言过滤 |
| 已有网页 URL | 用 [moli](https://github.com/lexmount/moli) 在本地取正文。需要登录、交互或验证画面时用 `playwright-cli` |
| 教程、报错、事实查询，或专用工具查不到 | `exa-mcp`：用 `objective` 指定优先来源和排除项。摘要足够就不重复抓取，缺上下文时再取原文 |
| 强实时信息、新闻，或以上工具无结果 | Web Search |

MCP 工具未直接暴露时，用当前客户端的工具发现机制核对名称和参数。Exa 按用量计费，单次查询能解决时不启动多步研究；遇到 429 先区分限流与额度耗尽，再决定是否重试

## 用 moli 读取网页

```bash
moli fetch --fail --dump markdown --wait done --timeout-ms 25000 "https://example.com"

# 动态正文晚于页面加载，等待实际内容节点
moli fetch --fail --dump markdown --wait-selector "main article" --timeout-ms 25000 "https://example.com"

# 只取一个值时省略 --dump，否则输出的是页面而非表达式结果
moli fetch --fail --eval 'document.querySelector("h1")?.textContent' "https://example.com"
```

其他就绪条件见 `moli fetch --help`：`--wait-script`、`--wait networkidle`、`--wait domstable`

本地抓取失败或正文不全时，公开 URL 可改用 Exa Fetch 或 Jina。不要把内网地址、签名链接或含凭据的 URL 交给远程服务

```bash
curl --fail --show-error --silent "https://r.jina.ai/https://example.com" -H "Authorization: Bearer $JINA_KEY"
```
