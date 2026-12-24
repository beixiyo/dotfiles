/**
 * fscp 纯逻辑层：跨 Shell 远端命令构造、传输策略规划、路径规范化与探测解析
 */

import { lstatSync, statSync } from 'node:fs'
import { basename, relative, resolve } from 'node:path'

/**
 * 远端脚本开头：按字节还原十六进制参数 $1 为变量 p，并保留 ~ 与 ~/ 的 HOME 语义
 * 约束：本段及所有传入 buildRemoteCmd 的 body 禁止包含单引号与反斜杠，
 * 确保外层单引号包裹时在 POSIX sh / bash / zsh / fish / csh 下语义完全一致
 */
export const REMOTE_PRELUDE = [
  'p=$(LC_ALL=C awk -v h="$1" -v x=0123456789abcdef -v fmt=%c "BEGIN{for(i=1;i<=length(h);i+=2)printf fmt,(index(x,substr(h,i,1))-1)*16+index(x,substr(h,i+1,1))-1; printf fmt, 46}")',
  'p=${p%.}',
  'case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME/${p#??}" ;; esac',
  '',
].join('\n')

export const REMOTE_UPLOAD_TAR_SCRIPT = 'mkdir -p -- "$p" && tar -xf - -C "$p"'

export const REMOTE_DOWNLOAD_TAR_SCRIPT = 'while [ "$p" != "/" ] && [ "${p%/}" != "$p" ]; do p=${p%/}; done; COPYFILE_DISABLE=1 tar -cf - -C "$p" .'

/** 远端路径类型探测脚本：输出唯一标记行，免疫远端登录脚本向 stdout 打印的欢迎语 */
export const REMOTE_PROBE_SCRIPT = [
  'while [ "$p" != "/" ] && [ "${p%/}" != "$p" ]; do p=${p%/}; done',
  'if [ -d "$p" ]; then',
  '  if [ "$p" = "/" ]; then',
  '    echo ""',
  '    echo "__FSCP_TYPE__=root"',
  '  else',
  '    case "$p" in',
  '      .|..|*/.|*/..) n=$(basename "$(cd -P -- "$p" && pwd)") ;;',
  '      *) n=${p##*/} ;;',
  '    esac',
  '    echo ""',
  '    echo "__FSCP_TYPE__=d"',
  '    printf "%s%s" "__FSCP_NAME__=" "$n"',
  '    echo ""',
  '  fi',
  'elif [ -f "$p" ]; then',
  '  echo ""',
  '  echo "__FSCP_TYPE__=f"',
  'else',
  '  echo ""',
  '  echo "__FSCP_TYPE__=missing"',
  'fi',
].join('\n')

/** 把任意 UTF-8 字符串按字节编码为纯小写十六进制 */
export function hexEncode(text: string): string {
  return Buffer.from(text, 'utf8').toString('hex')
}

/**
 * 组装交给远端 POSIX sh 执行的命令字符串
 */
export function buildRemoteCmd(bodyScript: string, remoteArg: string): string {
  const fullScript = `${REMOTE_PRELUDE}${bodyScript}`
  if (fullScript.includes('\'') || fullScript.includes('\\')) {
    throw new Error('Remote script must not contain single quotes or backslashes')
  }
  const encodedArg = hexEncode(remoteArg)
  return `sh -c '${fullScript}' fscp ${encodedArg}`
}

/**
 * 解析远端探测输出，仅读取最后出现的 __FSCP_TYPE__ / __FSCP_NAME__ 标记行
 */
export function parseProbeOutput(stdout: string): RemoteProbeResult {
  let remoteType = ''
  let remoteName = ''

  for (const rawLine of stdout.split(/\r?\n/)) {
    if (rawLine.startsWith('__FSCP_TYPE__=')) {
      remoteType = rawLine.slice('__FSCP_TYPE__='.length)
    }
    else if (rawLine.startsWith('__FSCP_NAME__=')) {
      remoteName = rawLine.slice('__FSCP_NAME__='.length)
    }
  }

  if (remoteType === 'd') return { type: 'd', name: remoteName }
  if (remoteType === 'f') return { type: 'f' }
  if (remoteType === 'root') return { type: 'root' }
  return { type: 'missing' }
}

/** 避免 scp 把以 "-" 开头或含 ":" 的相对路径误解析为选项或 host:path */
export function safeScpLocalPath(localItem: string): string {
  if (localItem.startsWith('/') || localItem.startsWith('./') || localItem.startsWith('../')) {
    return localItem
  }
  return `./${localItem}`
}

/** 补尾斜杠明确远端/本地 scp 目标为目录，防止目录不存在时单文件被静默改名 */
export function ensureTrailingSlash(dirPath: string): string {
  return dirPath.endsWith('/') ? dirPath : `${dirPath}/`
}

/** 剥离除根路径 `/` 外的多余尾斜杠 */
export function cleanTrailingSlashes(targetPath: string): string {
  let result = targetPath
  while (result.length > 1 && result.endsWith('/')) {
    result = result.slice(0, -1)
  }
  return result
}

/**
 * 规划上传方式：
 * - 含任意目录，或跨子目录选了同名普通文件 -> 走 tar 管道保留相对路径
 * - 纯普通文件且无重名冲突 -> 走 scp（支持进度显示）
 */
export function planUpload(options: UploadPlanOptions): UploadPlan {
  const {
    baseDir,
    selectedPaths,
    remoteDest,
    isDirectory = defaultIsDirectory,
  } = options

  let hasDirectory = false
  let hasDuplicateBasename = false
  const seenBasenames = new Set<string>()

  for (const item of selectedPaths) {
    if (isDirectory(item)) {
      hasDirectory = true
      break
    }
    const name = basename(cleanTrailingSlashes(item))
    if (seenBasenames.has(name)) {
      hasDuplicateBasename = true
    }
    else {
      seenBasenames.add(name)
    }
  }

  if (hasDirectory || hasDuplicateBasename) {
    // 仅使用词法 resolve（不解引用符号链接），避免指向外部的软链相对路径逃逸
    const normalizedBase = resolve(baseDir)
    const relativePaths = selectedPaths.map((item) => {
      const normalizedItem = resolve(cleanTrailingSlashes(item))
      const rel = relative(normalizedBase, normalizedItem)
      return rel === '' ? '.' : rel
    })

    return {
      mode: 'tar',
      baseDir: normalizedBase,
      relativePaths,
      reason: hasDirectory ? 'directory' : 'duplicate-filenames',
    }
  }

  return {
    mode: 'scp',
    localPaths: selectedPaths.map(safeScpLocalPath),
    remoteDest: ensureTrailingSlash(remoteDest),
  }
}

/**
 * 构建本地 tar 打包命令：macOS 下同时剥离 AppleDouble(._*) 与 xattr，Linux 下保持通用参数
 */
export function buildLocalTarCommand(
  baseDir: string,
  relativePaths: string[],
  isMac = process.platform === 'darwin',
): LocalTarCommand {
  if (isMac) {
    return {
      cmd: ['tar', '--no-xattrs', '--no-mac-metadata', '-cf', '-', '-C', baseDir, '--', ...relativePaths],
      env: { COPYFILE_DISABLE: '1' },
    }
  }
  return {
    cmd: ['tar', '-cf', '-', '-C', baseDir, '--', ...relativePaths],
    env: {},
  }
}

/**
 * 校验并拼接下载目录的本地落盘路径，防止空名或含路径分隔符的名称逃逸到目标目录之外
 */
export function resolveDownloadTargetDir(localDest: string, remoteName: string): string | null {
  if (!remoteName || remoteName === '.' || remoteName === '..' || remoteName.includes('/')) {
    return null
  }
  const cleanLocal = cleanTrailingSlashes(localDest)
  return cleanLocal === '/' ? `/${remoteName}` : `${cleanLocal}/${remoteName}`
}

/**
 * 解析 `fzf --print-query` 返回值，区分选中列表项、无匹配手输回退、取消与错误
 */
export function parsePickHostResult(exitCode: number, rawOutput: string): PickHostResult {
  const lines = rawOutput.replace(/\r?\n$/, '').split(/\r?\n/)

  if (exitCode === 0) {
    const selected = lines[lines.length - 1] ?? ''
    return selected ? { status: 'selected', host: selected } : { status: 'empty' }
  }
  if (exitCode === 1) {
    const typed = (lines[0] ?? '').trim()
    return typed ? { status: 'selected', host: typed } : { status: 'empty' }
  }
  if (exitCode === 130) {
    return { status: 'cancelled' }
  }
  return { status: 'error', exitCode }
}

function defaultIsDirectory(itemPath: string): boolean {
  try {
    // 遵循原 Zsh `[[ -d "$path" ]]` 语义：指向目录的软链视为目录，断链退回 lstat 视为非目录
    return statSync(itemPath).isDirectory()
  }
  catch {
    try {
      return lstatSync(itemPath).isDirectory()
    }
    catch {
      return false
    }
  }
}

export type RemoteProbeResult
  = | { type: 'd', name: string }
    | { type: 'f' }
    | { type: 'root' }
    | { type: 'missing' }

export interface UploadPlanOptions {
  baseDir: string
  selectedPaths: string[]
  remoteDest: string
  /** 仅用于测试注入，默认使用 fs.statSync */
  isDirectory?: (itemPath: string) => boolean
}

export type UploadPlan
  = | {
    mode: 'tar'
    baseDir: string
    relativePaths: string[]
    reason: 'directory' | 'duplicate-filenames'
  }
  | {
    mode: 'scp'
    localPaths: string[]
    remoteDest: string
  }

export interface LocalTarCommand {
  cmd: string[]
  env: Record<string, string>
}

export type PickHostResult
  = | { status: 'selected', host: string }
    | { status: 'cancelled' }
    | { status: 'empty' }
    | { status: 'error', exitCode: number }
