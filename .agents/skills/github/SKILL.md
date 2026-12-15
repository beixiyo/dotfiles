---
name: github
description: >-
  通过 gh CLI 查询 GitHub 上的信息：仓库元数据、源码文件、分支、提交、release 与 changelog、Issue、PR，也用于克隆或下载仓库做本地实验，以及用户明确要求时提 PR、建 Issue 等远端操作；
  不必等用户给出仓库或链接：需要了解某个库的源码实现、已知问题与讨论、版本变更、维护状态，或找参考实现与同类项目时，应主动使用；
  用户给出 owner/repo、GitHub 链接，或提到 issue、PR 时也使用
---

## 选择仓库和输出格式

- 仓库名不确定时先用 `gh search repos`。跨仓库按代码片段搜索优先用 `gh-grep-mcp`
- `gh api` 端点里的 `{owner}`、`{repo}`、`{branch}` 取自当前仓库或 `GH_REPO`。查其他仓库时填实际值；示例里的路径、编号等自行替换。含 `?` 或 `{}` 的端点加引号，避免 Shell 展开
- 短输出直接读。只需部分字段时，子命令用 `--json` 选字段，`gh api` 返回 JSON 时可用 `--jq` 筛选。列表先看少量结果，需要全部分页数据时用 `gh api --paginate`

## 核心命令

### 仓库信息
```bash
# 建议优先使用 JSON 输出，避免 README 导致输出过长
gh repo view {owner}/{repo} --json name,description,primaryLanguage,stargazerCount,url
```

### 文件和目录

- 默认返回 JSON，`content` 按 `encoding` 解码。指定 `Accept: application/vnd.github.raw+json` 可直接读取原文，超过 1 MB 的文件优先用此方式
- 默认读取仓库默认分支，指定版本用 `?ref=<分支名、标签或提交 SHA>`

```bash
# 指定标签下的文件原文，以及默认分支的 README 原文
gh api -H 'Accept: application/vnd.github.raw+json' "repos/cli/cli/contents/README.md?ref=v2.83.2"
gh api -H 'Accept: application/vnd.github.raw+json' "repos/{owner}/{repo}/readme"

# 目录返回条目列表
gh api "repos/{owner}/{repo}/contents/{path}" --jq '.[].name'

# 默认 JSON 格式：只在 encoding 为 base64 时提取并解码 content
gh api "repos/{owner}/{repo}/contents/README.md" --jq 'select(.encoding == "base64") | .content' | base64 -d
```

### 分支和提交
```bash
# 列出所有分支名称
gh api --paginate "repos/{owner}/{repo}/branches" --jq '.[].name'

# 获取最近 3 条提交记录（格式化输出）
gh api "repos/{owner}/{repo}/commits?per_page=3" --jq '.[] | {sha: .sha[0:7], message: .commit.message, author: .commit.author.name}'
```

### Issue 和 PR
```bash
# 列表显示（带限制）
gh issue list --repo {owner}/{repo} --limit 5
gh pr list --repo {owner}/{repo} --limit 5

# 搜索特定关键词的 Issue
gh issue list --repo {owner}/{repo} --search "{keyword}" --limit 5

# 获取 PR 详情（JSON）
gh api "repos/{owner}/{repo}/pulls/{number}" --jq '{title, body, state, html_url}'
```

### 搜索仓库、Issue 与 release
```bash
# 定位仓库（按 star 排序，限制数量）
gh search repos "{keywords}" --language {lang} --sort stars --limit 5 --json fullName,description,stargazersCount,updatedAt

# 跨仓库或指定仓库搜 Issue / PR（--repo 可省略做全站搜索）
gh search issues "{keywords}" --repo {owner}/{repo} --state open --limit 5 --json title,url,state,updatedAt
gh search prs "{keywords}" --repo {owner}/{repo} --limit 5 --json title,url,state

# 版本与 changelog
gh release list --repo {owner}/{repo} --limit 5 --exclude-pre-releases
# 省略标签时查看最新发布
gh release view --repo {owner}/{repo} "{tag}" --json body --jq '.body'
```

## 查询与写入边界

- `gh api` 加 `-f` 或 `-F` 后默认改用 POST。传查询参数时显式指定 GET，例如 `gh api -X GET "repos/{owner}/{repo}/commits" -F per_page=3`
- **改动远端须用户明确要求**（如 `gh repo edit`、创建或合并 PR、建 Issue、评论、fork、push）。执行 `gh api -X POST "{endpoint}" -f key=value` 等写操作前，确认目标仓库、内容和影响
- 克隆或下载源码做实验时用新建的临时目录，不改用户已有仓库的分支和工作区

## 仓库搜索失败时

遇到 422 先读错误原因，查询语法或参数有误就修正，不原样重试。仅查公开仓库且本地 `gh` 无法认证时，可匿名查询；匿名额度低，只作兜底

```bash
curl -fsSG "https://api.github.com/search/repositories" --data-urlencode "q={keywords} language:{lang}" -d sort=stars -d per_page=5 \
  | jq '.items[] | {full_name, description, stargazers_count}'
```
