#!/usr/bin/env bun
// 仅另一格时直接投递；多格时只投递到同标签页所有前台 AI CLI（含 Tern ACP / omp）
// 前台 nvim 判定沿用 ~/.config/tmux/scripts/lib/nvim-detect.sh 约定：
// 只读实时前台进程组，排除 --headless/--embed 与 T/X/Z 挂起进程，仅白名单包装程序扫描后代

import { spawnSync } from 'child_process'

const AI_NAMES = new Set([
  'pi',
  'codex',
  'claude',
  'grok',
  'opencode',
  'agy',
  'gemini',
  'aider',
  'copilot',
  'cursor-agent',
  'omp',
])

const NVIM_NAMES = new Set([
  'nvim',
  'vim',
  'vi',
  'view',
  'vimdiff',
  'nvimdiff',
  'gvim',
  'gview',
])

const EDITOR_WRAPPERS = new Set([
  'sudo',
  'doas',
  'su',
  'env',
  'nice',
  'nohup',
  'stdbuf',
  'time',
  'script',
  'git',
  'lazygit',
  'gitui',
  'jj',
  'hg',
  'crontab',
  'fzf',
  'yazi',
  'lf',
  'ranger',
  'nnn',
  'vifm',
  'sh',
  'bash',
  'zsh',
  'dash',
  'ksh',
  'fish',
])

const JS_RUNTIMES = new Set(['node', 'bun', 'deno'])
const JS_SUBCOMMANDS = new Set(['run', 'x', 'exec'])
const JS_VALUE_FLAGS = new Set([
  '-r',
  '--require',
  '--import',
  '--preload',
  '-c',
  '--config',
  '--env-file',
  '--cwd',
  '--conditions',
  '-C',
  '-e',
  '--eval',
  '-p',
  '--print',
])

function baseName(value: string): string {
  const normalized = value.replace(/\\/g, '/')
  const idx = normalized.lastIndexOf('/')
  return idx >= 0 ? normalized.slice(idx + 1) : normalized
}

function isNvimName(value: string): boolean {
  const name = baseName(value)
  return NVIM_NAMES.has(name) || name.includes('nvim')
}

function opensEditorAsChild(value: string): boolean {
  return EDITOR_WRAPPERS.has(baseName(value))
}

function isAiName(value: string): boolean {
  const name = baseName(value).replace(/\.exe$/i, '')
  return AI_NAMES.has(name)
}

function stripScriptExt(value: string): string {
  return baseName(value).replace(/\.(?:m|c)?js$/, '')
}

function isHeadlessArgv(argv: string[]): boolean {
  return argv.some(arg => arg === '--headless' || arg === '--embed')
}

function runCmd(cmd: string, args: string[]): string | null {
  const res = spawnSync(cmd, args, { encoding: 'utf-8' })
  if (res.status !== 0) return null
  return res.stdout ?? ''
}

function isHeadlessPid(pid: number): boolean {
  const args = runCmd('ps', ['-o', 'args=', '-p', String(pid)])
  if (!args) return false
  return args.includes('--headless') || args.includes('--embed')
}

function isRunningInForeground(pid: number): boolean {
  const out = runCmd('ps', ['-o', 'state=,pgid=,tpgid=', '-p', String(pid)])
  if (!out) return false
  const parts = out.trim().split(/\s+/)
  if (parts.length < 3) return false
  const [state, pgid, tpgid] = parts
  if (pgid !== tpgid) return false
  return !/[TXZ]/.test(state)
}

function descendantRunsNvim(pid: number): boolean {
  const out = runCmd('pgrep', ['-P', String(pid)])
  if (!out) return false

  for (const raw of out.trim().split(/\s+/)) {
    const childPid = Number(raw)
    if (!Number.isInteger(childPid) || childPid <= 0) continue

    const comm = runCmd('ps', ['-o', 'comm=', '-p', String(childPid)])?.trim()
    if (!comm) continue

    if (isNvimName(comm) && isRunningInForeground(childPid) && !isHeadlessPid(childPid)) {
      return true
    }
    if (descendantRunsNvim(childPid)) return true
  }

  return false
}

function paneRunsNvim(proc: TernProcessInfo): boolean {
  const fg = proc.foreground
  if (!fg) return false

  if (isNvimName(fg.name)) {
    return !isHeadlessArgv(fg.argv ?? []) && isRunningInForeground(fg.pid)
  }
  if (opensEditorAsChild(fg.name)) {
    return descendantRunsNvim(fg.pid)
  }
  return false
}

function findJsEntry(args: string[]): string | undefined {
  let i = 0
  while (i < args.length) {
    const arg = args[i]
    if (!arg) {
      i += 1
      continue
    }
    if (arg === '--') {
      return args[i + 1]
    }
    if (JS_VALUE_FLAGS.has(arg)) {
      i += 2
      continue
    }
    if (arg.startsWith('-')) {
      i += 1
      continue
    }
    if (JS_SUBCOMMANDS.has(arg)) {
      i += 1
      continue
    }
    return arg
  }
  return undefined
}

function matchesAiEntry(exe: string, args: string[] = []): boolean {
  if (isAiName(exe)) return true

  const name = baseName(exe)
  // Tern auto_acp 通过 `tern acp <agent>` 在 PTY 中承载 ACP 会话
  if (name === 'tern' && args[0] === 'acp') return true
  if (JS_RUNTIMES.has(name)) {
    const entry = findJsEntry(args)
    if (entry && isAiName(stripScriptExt(entry))) return true
  }

  return false
}

function paneRunsAi(proc: TernProcessInfo, paneMeta?: InspectPane): boolean {
  const fg = proc.foreground
  const isIdleLoginShell = Boolean(fg && proc.child && fg.pid === proc.child.pid)
  // 仅当不是回到空闲登录 shell 时才信任 omp_session_file，防止 omp 异常退出后残留用户变量误判
  if (paneMeta?.omp_session_file && !isIdleLoginShell) return true

  if (fg && isRunningInForeground(fg.pid)) {
    const fgArgs = fg.argv?.slice(1) ?? []
    if (matchesAiEntry(fg.name, fgArgs)) return true
    if (fg.argv?.[0] && matchesAiEntry(fg.argv[0], fgArgs)) return true
  }

  const probePid = proc.child?.pid ?? fg?.pid
  if (!probePid) return false

  const tty = runCmd('ps', ['-o', 'tty=', '-p', String(probePid)])?.trim()
  if (!tty || tty === '?' || tty === '??') return false

  const ttyName = tty.replace(/^\/dev\//, '')
  const lines = runCmd('ps', ['-ww', '-t', ttyName, '-o', 'state=,pgid=,tpgid=,args='])
  if (!lines) return false

  for (const line of lines.split('\n')) {
    const trimmed = line.trim()
    if (!trimmed) continue

    const match = /^(\S+)\s+(\S+)\s+(\S+)\s+(.*)$/.exec(trimmed)
    if (!match) continue

    const [, state, pgid, tpgid, argsStr] = match
    if (pgid !== tpgid) continue
    if (/[TXZ]/.test(state)) continue

    const tokens = argsStr.trim().split(/\s+/)
    if (tokens.length === 0) continue
    if (matchesAiEntry(tokens[0], tokens.slice(1))) return true
  }

  return false
}

function inspectTab(data: InspectData): { currentId: string, tab: InspectTab } | null {
  const envPane = process.env.TERN_PANE?.trim()
  if (envPane) {
    for (const session of data.sessions ?? []) {
      for (const tab of session.tabs ?? []) {
        if (tab.blocks.some(block => String(block.id) === envPane)) {
          return { currentId: envPane, tab }
        }
      }
    }
    return null
  }

  const shownSession = (data.sessions ?? []).find(session => session.shown)
  const shownTab = shownSession?.tabs.find(tab => tab.shown)
  const focusedBlock = shownTab?.blocks.find(block => block.focused)
  if (!shownTab || !focusedBlock) return null

  return { currentId: String(focusedBlock.id), tab: shownTab }
}

function queryProcess(blockId: number): TernProcessInfo | null {
  const out = runCmd('tern', ['process', String(blockId), '--json'])
  if (!out) return null

  try {
    return JSON.parse(out) as TernProcessInfo
  }
  catch {
    return null
  }
}

async function main(): Promise<void> {
  const chunks: Buffer[] = []
  for await (const chunk of process.stdin) chunks.push(chunk as Buffer)
  const text = Buffer.concat(chunks).toString('utf-8')
  if (text.length === 0) process.exit(1)

  const inspectOut = runCmd('tern', ['inspect', '--json'])
  if (!inspectOut) process.exit(1)

  let inspectData: InspectData
  try {
    inspectData = JSON.parse(inspectOut) as InspectData
  }
  catch {
    process.exit(1)
  }

  const located = inspectTab(inspectData)
  if (!located) process.exit(1)

  const paneMetaMap = new Map<string, InspectPane>()
  for (const pane of inspectData.panes ?? []) {
    paneMetaMap.set(String(pane.pane), pane)
  }

  // 只统计可接收 PTY 输入的存活终端块，跳过文件/浏览器等非终端块及已退出块
  const siblings = located.tab.blocks.filter(
    block => String(block.id) !== located.currentId && block.live === true && block.exited == null,
  )
  if (siblings.length === 0) process.exit(1)

  const targets: number[] = []
  for (const block of siblings) {
    const proc = queryProcess(block.id)
    if (siblings.length === 1) {
      if (proc && paneRunsNvim(proc)) continue
      targets.push(block.id)
    }
    else {
      if (!proc) continue
      if (paneRunsNvim(proc)) continue
      if (!paneRunsAi(proc, paneMetaMap.get(String(block.id)))) continue
      targets.push(block.id)
    }
  }

  if (targets.length === 0) {
    process.exit(siblings.length > 1 ? 2 : 1)
  }

  let exitCode = 0
  for (const targetId of targets) {
    // `--` 确保以 `-` 开头或含 `--json` 等字面文本不会被 tern 当作选项解析
    const res = spawnSync('tern', ['send', String(targetId), 'paste', '--', text], {
      encoding: 'utf-8',
    })
    if (res.status !== 0) exitCode = 1
  }

  process.exit(exitCode)
}

await main()

type InspectBlock = {
  id: number
  live: boolean
  exited: number | null
  focused: boolean
}

type InspectTab = {
  id: number
  shown: boolean
  blocks: InspectBlock[]
}

type InspectSession = {
  id: number
  shown: boolean
  tabs: InspectTab[]
}

type InspectPane = {
  pane: number
  omp_session_file?: string | null
}

type InspectData = {
  sessions?: InspectSession[]
  panes?: InspectPane[]
}

type ProcessEntry = {
  pid: number
  name: string
  argv?: string[]
  cwd?: string
}

type TernProcessInfo = {
  pane: number
  child?: ProcessEntry | null
  group?: number | null
  foreground?: ProcessEntry | null
}
