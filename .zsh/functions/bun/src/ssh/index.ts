#!/usr/bin/env bun

/**
 * SSH 交互入口：
 * - `pick-host [initialQuery]`：供 fssh 选择主机（结果输出到 stdout，由 Zsh 发起 ssh）
 * - `fscp [baseDir]`：交互式上传 / 下载文件与目录
 */

import { existsSync, mkdirSync, rmdirSync, statSync } from 'node:fs'
import { createInterface } from 'node:readline/promises'
import { FUNC_DIR, fzf, shellQuote } from '../fzf-shared'
import { assertCmd, die, hasCmd, log, logErr, logWarn } from '../utils'
import { listSshHosts } from './config'
import {
  REMOTE_DOWNLOAD_TAR_SCRIPT,
  REMOTE_PROBE_SCRIPT,
  REMOTE_UPLOAD_TAR_SCRIPT,
  buildLocalTarCommand,
  buildRemoteCmd,
  cleanTrailingSlashes,
  ensureTrailingSlash,
  parsePickHostResult,
  parseProbeOutput,
  planUpload,
  resolveDownloadTargetDir,
  safeScpLocalPath,
} from './transfer'

const HOST_PREVIEW_CMD = `${shellQuote(`${FUNC_DIR}/_preview/ssh-host.sh`)} {}`
const FILE_PREVIEW_CMD = `${shellQuote(`${FUNC_DIR}/_preview/ff.sh`)} {}`

async function main(): Promise<void> {
  const [subcommand, ...rest] = process.argv.slice(2)

  if (subcommand === 'pick-host') {
    assertCmd('fzf')
    const host = await pickHost('SSH > ', rest[0] ?? '')
    if (host) process.stdout.write(host)
    return
  }

  if (subcommand === 'fscp') {
    await runFscp(rest[0] ?? '.')
    return
  }

  die('Usage: ssh/index.ts <pick-host [query] | fscp [baseDir]>')
}

async function pickHost(prompt: string, initialQuery = ''): Promise<string | null> {
  const hosts = listSshHosts()
  const proc = Bun.spawn([
    'fzf',
    '--prompt', prompt,
    '--query', initialQuery,
    '--print-query',
    '--height', '~50%',
    '--reverse',
    '--bind', fzf.scrollBinds,
    '--preview', HOST_PREVIEW_CMD,
    '--preview-window', 'right:45%:border-left:wrap',
  ], {
    stdin: Buffer.from(hosts.join('\n')),
    stdout: 'pipe',
    stderr: 'inherit',
  })

  const [rawOutput, exitCode] = await Promise.all([
    new Response(proc.stdout).text(),
    proc.exited,
  ])

  const parsed = parsePickHostResult(exitCode, rawOutput)
  switch (parsed.status) {
    case 'selected':
      return parsed.host
    case 'cancelled':
      return null
    case 'empty':
      logWarn('no host selected')
      return null
    case 'error':
      die(`fzf failed (exit ${parsed.exitCode})`)
  }
}

async function runFzfWithInput(args: string[], input: string): Promise<string | null> {
  const proc = Bun.spawn(['fzf', '--bind', fzf.scrollBinds, ...args], {
    stdin: Buffer.from(input),
    stdout: 'pipe',
    stderr: 'inherit',
  })

  const [rawOutput, exitCode] = await Promise.all([
    new Response(proc.stdout).text(),
    proc.exited,
  ])

  return handleFzfExit(exitCode, rawOutput)
}

/**
 * 流式把 fd / find 输出直接送入 fzf，不整批缓存也不受上游 SIGPIPE 干扰
 */
async function runFzfFromStream(
  producerCmd: string[],
  fzfArgs: string[],
): Promise<string | null> {
  const producer = Bun.spawn(producerCmd, {
    stdin: 'ignore',
    stdout: 'pipe',
    stderr: 'ignore',
  })

  const picker = Bun.spawn(['fzf', '--bind', fzf.scrollBinds, ...fzfArgs], {
    stdin: producer.stdout,
    stdout: 'pipe',
    stderr: 'inherit',
  })

  const [rawOutput, exitCode] = await Promise.all([
    new Response(picker.stdout).text(),
    picker.exited,
  ])

  // fzf 提前选中退出时主动回收仍在扫描的 fd/find 子进程
  producer.kill()
  await producer.exited

  return handleFzfExit(exitCode, rawOutput)
}

function handleFzfExit(exitCode: number, rawOutput: string): string | null {
  if (exitCode === 0) return rawOutput.replace(/\r?\n$/, '')
  if (exitCode === 130) return null
  if (exitCode === 1) {
    logWarn('no matching item selected')
    return null
  }
  die(`fzf failed (exit ${exitCode})`)
}

/**
 * 通过 readline 读取单行远端路径，天然规避 Zsh vi-mode 下 "jk" 误切模式
 */
async function promptLine(promptText: string): Promise<string | null> {
  if (!process.stdin.isTTY) {
    const rl = createInterface({ input: process.stdin, output: process.stderr, terminal: false })
    try {
      const answer = await rl.question(promptText)
      return answer.length > 0 ? answer : null
    }
    catch {
      return null
    }
    finally {
      rl.close()
    }
  }

  const rl = createInterface({ input: process.stdin, output: process.stderr, terminal: true })
  const controller = new AbortController()
  const onSigint = () => {
    process.stderr.write('\n')
    controller.abort()
  }
  rl.once('SIGINT', onSigint)

  try {
    const answer = await rl.question(promptText, { signal: controller.signal })
    return answer.length > 0 ? answer : null
  }
  catch {
    return null
  }
  finally {
    rl.off('SIGINT', onSigint)
    rl.close()
  }
}

function buildLocalFileFinder(baseDir: string, dirsOnly: boolean): string[] {
  const fdBin = hasCmd('fd') ? 'fd' : hasCmd('fdfind') ? 'fdfind' : null
  const findBase = baseDir.startsWith('-') ? `./${baseDir}` : baseDir

  if (fdBin) {
    const fdCmd = [
      fdBin,
      ...(dirsOnly ? ['--type', 'd'] : []),
      '--hidden',
      '--no-ignore',
      '--exclude', '.git',
      '--exclude', '**/node_modules/*',
      '--',
      '.',
      baseDir,
    ]
    if (!dirsOnly) return fdCmd
    // Download 目标目录列表把基准目录本身置顶，避免无子目录时列表为空
    return ['sh', '-c', 'printf "%s\\n" "$1"; shift; exec "$@"', 'fscp', baseDir, ...fdCmd]
  }

  return [
    'find',
    findBase,
    '-maxdepth', dirsOnly ? '3' : '4',
    '(', '-name', '.git', '-o', '-path', '*/node_modules/*', ')', '-prune',
    '-o', ...(dirsOnly ? ['-type', 'd'] : []), '-print',
  ]
}

async function runPipedTransfer(
  upstreamCmd: string[],
  downstreamCmd: string[],
  upstreamEnv: Record<string, string> = {},
): Promise<boolean> {
  const upstream = Bun.spawn(upstreamCmd, {
    stdin: 'inherit',
    stdout: 'pipe',
    stderr: 'inherit',
    env: { ...process.env, ...upstreamEnv },
  })

  const downstream = Bun.spawn(downstreamCmd, {
    stdin: upstream.stdout,
    stdout: 'inherit',
    stderr: 'inherit',
  })

  const [upCode, downCode] = await Promise.all([upstream.exited, downstream.exited])
  return upCode === 0 && downCode === 0
}

function runInherited(cmd: string[]): number {
  const result = Bun.spawnSync(cmd, {
    stdin: 'inherit',
    stdout: 'inherit',
    stderr: 'inherit',
  })
  return result.exitCode
}

async function runFscp(baseDir: string): Promise<void> {
  assertCmd('fzf')

  if (!existsSync(baseDir) || !statSync(baseDir).isDirectory()) {
    die(`directory not found: ${baseDir}`)
  }

  const action = await runFzfWithInput(
    ['--prompt', 'SCP Action > ', '--height', '~30%', '--reverse'],
    '^ Upload (Local -> Remote)\nv Download (Remote -> Local)\n',
  )
  if (!action) return

  if (action.includes('Upload')) {
    await handleUpload(baseDir)
  }
  else if (action.includes('Download')) {
    await handleDownload(baseDir)
  }
}

async function handleUpload(baseDir: string): Promise<void> {
  const selectedText = await runFzfFromStream(
    buildLocalFileFinder(baseDir, false),
    [
      '-m',
      '--prompt', 'Local files/dirs (Tab select) > ',
      '--height', '~50%',
      '--reverse',
      '--preview', FILE_PREVIEW_CMD,
      '--preview-window', 'right:50%:border-left:wrap',
    ],
  )
  if (!selectedText) return

  const selectedPaths = selectedText.split('\n').filter(line => line.length > 0)
  if (selectedPaths.length === 0) return

  const sshHost = await pickHost('Select Host > ')
  if (!sshHost) return

  const remoteDest = await promptLine('Remote destination directory > ')
  if (!remoteDest) return

  const plan = planUpload({ baseDir, selectedPaths, remoteDest })

  if (plan.mode === 'tar') {
    if (plan.reason === 'duplicate-filenames') {
      logWarn('duplicate filenames detected; using tar to preserve relative paths')
    }
    const localTar = buildLocalTarCommand(plan.baseDir, plan.relativePaths)
    const remoteCmd = buildRemoteCmd(REMOTE_UPLOAD_TAR_SCRIPT, remoteDest)

    log(`tar ${plan.relativePaths.join(' ')} | ssh ${sshHost}:${remoteDest}`)
    const ok = await runPipedTransfer(localTar.cmd, ['ssh', sshHost, remoteCmd], localTar.env)
    if (!ok) process.exit(1)
    return
  }

  log(`scp ${selectedPaths.join(' ')} ${sshHost}:${plan.remoteDest}`)
  const exitCode = runInherited(['scp', '--', ...plan.localPaths, `${sshHost}:${plan.remoteDest}`])
  if (exitCode !== 0) process.exit(exitCode)
}

async function handleDownload(baseDir: string): Promise<void> {
  const sshHost = await pickHost('Select Host > ')
  if (!sshHost) return

  const remoteTarget = await promptLine('Remote file or directory > ')
  if (!remoteTarget) return

  const localDest = await runFzfFromStream(
    buildLocalFileFinder(baseDir, true),
    [
      '--prompt', 'Local Dest Dir > ',
      '--height', '~50%',
      '--reverse',
      '--preview', FILE_PREVIEW_CMD,
      '--preview-window', 'right:50%:border-left:wrap',
    ],
  )
  if (!localDest) return

  const probeCmd = buildRemoteCmd(REMOTE_PROBE_SCRIPT, remoteTarget)
  const probeProc = Bun.spawnSync(['ssh', sshHost, probeCmd], {
    stdin: 'inherit',
    stdout: 'pipe',
    stderr: 'inherit',
  })
  if (probeProc.exitCode !== 0) process.exit(probeProc.exitCode)

  const probe = parseProbeOutput(probeProc.stdout.toString())

  if (probe.type === 'd') {
    const targetDir = resolveDownloadTargetDir(localDest, probe.name)
    if (!targetDir) {
      die(`invalid remote directory name: ${probe.name}`)
    }

    const existedBefore = existsSync(targetDir)
    mkdirSync(targetDir, { recursive: true })

    const remoteTarCmd = buildRemoteCmd(REMOTE_DOWNLOAD_TAR_SCRIPT, remoteTarget)
    log(`ssh ${sshHost}:${remoteTarget} | tar -C ${targetDir}`)
    const ok = await runPipedTransfer(
      ['ssh', sshHost, remoteTarCmd],
      ['tar', '-xf', '-', '-C', targetDir],
    )
    if (!ok) {
      if (!existedBefore) {
        try {
          rmdirSync(targetDir)
        }
        catch {
          // 忽略非空目录或权限清理失败
        }
      }
      process.exit(1)
    }
    return
  }

  if (probe.type === 'f') {
    const cleanRemoteFile = cleanTrailingSlashes(remoteTarget)
    const scpLocalDest = ensureTrailingSlash(safeScpLocalPath(localDest))
    log(`scp ${sshHost}:${cleanRemoteFile} ${scpLocalDest}`)
    const exitCode = runInherited(['scp', '--', `${sshHost}:${cleanRemoteFile}`, scpLocalDest])
    if (exitCode !== 0) process.exit(exitCode)
    return
  }

  if (probe.type === 'root') {
    logErr('refusing to download remote root directory: /')
    process.exit(1)
  }

  logErr(`remote path not found: ${remoteTarget}`)
  process.exit(1)
}

if (import.meta.main) {
  main()
    .then(() => process.exit(0))
    .catch((error) => {
      logErr(error instanceof Error ? error.message : String(error))
      process.exit(1)
    })
}
