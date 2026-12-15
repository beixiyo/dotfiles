---
name: commit
description: 用户要求 commit、commit pathspec、提交或 push 时使用。确定提交来源，防止混入其他任务的改动，保护已有暂存内容
---

## 提交来源

- `commit` / 提交：只提交已暂存内容，不自动 add。暂存为空时告知用户
- `commit pathspec`：提交本次任务涉及文件的工作区版本，保留其他路径的暂存内容
- 用户明确指定的范围和来源优先。提交授权不包含 push

## 防止混提

- 结合 `git status --short` 逐块核对拟提交的差异。普通提交检查 HEAD → index，pathspec 检查目标路径 HEAD → worktree
- 混有用户、其他 Agent 的改动或归属不明的内容时，列出文件和具体改动，暂停并等待确认。用户已明确同意一并提交的除外
- 提交前复核差异，重新检查期间发生的变化。范围外的改动不阻塞提交

## Pathspec 直提

```bash
git commit -m "fix(scope): 简述修改" -- path/to/a path/to/b
```

- 只列精确文件，不用目录或通配符。pathspec 按整个文件提交，不能隔离同一文件内的不同修改，也会更新对应路径的 index
- 已跟踪文件直接提交。仅对本次任务新增且归属明确的未跟踪文件，允许先用 `git add -N -- <file>` 登记路径，再审查差异
- 除上述登记外，不用 add、reset、stash、restore 拼凑提交。提交失败时告知本次遗留的登记路径，不擅自清理

## 提交信息

- 采用 Conventional Commits，语言和 scope 参考近期 `git log`，无历史时用中文
- 标题概括最终改动，正文按需补充原因、重要行为和兼容影响
- Issue、Bug ID 按用户指定或已有上下文推断，修复的 Bug 若有编号必须附上

## 提交后

核对实际提交内容和剩余改动，确认范围外的暂存内容未变。报告提交号和必要的验证缺口
