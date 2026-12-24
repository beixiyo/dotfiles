/**
 * SSH config 递归解析：展开 Include、过滤通配符并去重保序
 */

import { existsSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { join, resolve } from 'node:path'

const GLOB_META_RE = /[*?[{]/

/**
 * 递归解析 SSH 配置文件及所有 Include，返回去重且保持出现顺序的有效 Host 列表
 *
 * @param configPath 主配置文件路径
 * @default `~/.ssh/config`
 */
export function listSshHosts(
  configPath?: string,
  options: ListSshHostsOptions = {},
): string[] {
  const homeDir = options.homeDir ?? homedir()
  const sshDir = join(homeDir, '.ssh')
  const rootConfig = configPath ?? join(sshDir, 'config')

  const seenFiles = new Set<string>()
  const seenHosts = new Set<string>()
  const hosts: string[] = []

  parseConfigFile(rootConfig, homeDir, sshDir, seenFiles, seenHosts, hosts)
  return hosts
}

function parseConfigFile(
  filePath: string,
  homeDir: string,
  sshDir: string,
  seenFiles: Set<string>,
  seenHosts: Set<string>,
  hosts: string[],
): void {
  if (!existsSync(filePath)) return

  let realFile: string
  let content: string
  try {
    realFile = realpathSync(filePath)
    if (seenFiles.has(realFile)) return
    seenFiles.add(realFile)
    if (!statSync(realFile).isFile()) return
    content = readFileSync(realFile, 'utf8')
  }
  catch {
    return
  }

  for (const rawLine of content.split(/\r?\n/)) {
    const parsed = parseDirectiveLine(rawLine)
    if (!parsed) continue

    const keyword = parsed.keyword.toLowerCase()
    if (keyword === 'include') {
      const patterns = tokenizeDirectiveValue(parsed.value, true)
      for (const pattern of patterns) {
        const expanded = expandIncludePattern(pattern, homeDir, sshDir)
        for (const matchedFile of matchIncludeFiles(expanded)) {
          parseConfigFile(matchedFile, homeDir, sshDir, seenFiles, seenHosts, hosts)
        }
      }
      continue
    }

    if (keyword === 'host') {
      const tokens = tokenizeDirectiveValue(parsed.value, false)
      for (const token of tokens) {
        if (isWildcardOrNegatedHost(token)) continue
        if (seenHosts.has(token)) continue
        seenHosts.add(token)
        hosts.push(token)
      }
    }
  }
}

/** 解析 `Key value`、`Key=value`、`Key = value` 三种 OpenSSH 指令写法 */
function parseDirectiveLine(rawLine: string): { keyword: string, value: string } | null {
  const trimmed = rawLine.trim()
  if (!trimmed || trimmed.startsWith('#')) return null

  const match = trimmed.match(/^([^\s=]+)(?:\s*=\s*|\s+)(.*)$/)
  if (!match) return null

  const keyword = match[1]
  const value = match[2].trim()
  if (!value) return null

  return { keyword, value }
}

/**
 * 拆解指令值：支持双引号包裹含空格路径，并在遇到独立 `#` 注释时停止
 */
function tokenizeDirectiveValue(value: string, allowQuotedSpaces: boolean): string[] {
  const tokens: string[] = []
  let current = ''
  let inQuotes = false

  for (let i = 0; i < value.length; i++) {
    const ch = value[i]
    if (ch === '"' && allowQuotedSpaces) {
      inQuotes = !inQuotes
      continue
    }

    if (!inQuotes && /\s/.test(ch)) {
      if (current.length > 0) {
        if (current.startsWith('#')) return tokens
        tokens.push(stripOuterQuotes(current))
        current = ''
      }
      continue
    }

    if (!inQuotes && ch === '#' && current.length === 0) {
      return tokens
    }

    current += ch
  }

  if (current.length > 0 && !current.startsWith('#')) {
    tokens.push(stripOuterQuotes(current))
  }

  return tokens
}

function stripOuterQuotes(token: string): string {
  if (token.length >= 2 && token.startsWith('"') && token.endsWith('"')) {
    return token.slice(1, -1)
  }
  return token
}

function isWildcardOrNegatedHost(token: string): boolean {
  return !token || token.includes('*') || token.includes('?') || token.startsWith('!')
}

/** OpenSSH 规范：相对 Include 路径相对于 `~/.ssh/` 解析 */
function expandIncludePattern(pattern: string, homeDir: string, sshDir: string): string {
  if (pattern === '~') return homeDir
  if (pattern.startsWith('~/')) return join(homeDir, pattern.slice(2))
  if (pattern.startsWith('/')) return pattern
  return join(sshDir, pattern)
}

function matchIncludeFiles(pattern: string): string[] {
  if (!GLOB_META_RE.test(pattern)) {
    return isReadableRegularFile(pattern) ? [pattern] : []
  }

  const { baseDir, relPattern } = splitGlobRoot(pattern)
  if (!existsSync(baseDir)) return []

  try {
    const glob = new Bun.Glob(relPattern)
    const matched: string[] = []
    for (const entry of glob.scanSync({ cwd: baseDir, dot: true, onlyFiles: true, followSymlinks: true })) {
      matched.push(resolve(baseDir, entry))
    }
    return matched.sort()
  }
  catch {
    return []
  }
}

/** 把绝对路径 glob 拆分为不含通配符的父目录与相对 glob，供 Bun.Glob 扫描 */
function splitGlobRoot(absPattern: string): { baseDir: string, relPattern: string } {
  const segments = absPattern.split('/')
  const prefix: string[] = []
  let restStart = segments.length

  for (let i = 0; i < segments.length; i++) {
    if (GLOB_META_RE.test(segments[i])) {
      restStart = i
      break
    }
    prefix.push(segments[i])
  }

  const baseDir = prefix.length <= 1 ? '/' : prefix.join('/')
  const relPattern = segments.slice(restStart).join('/')
  return { baseDir, relPattern }
}

function isReadableRegularFile(filePath: string): boolean {
  try {
    return statSync(filePath).isFile()
  }
  catch {
    return false
  }
}

export interface ListSshHostsOptions {
  /**
   * 覆盖用户主目录，主要用于测试隔离
   * @default os.homedir()
   */
  homeDir?: string
}
