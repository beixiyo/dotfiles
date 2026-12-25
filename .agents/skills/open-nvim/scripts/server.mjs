#!/usr/bin/env node
import { spawn } from 'node:child_process'
import { createServer } from 'node:http'
import { homedir, networkInterfaces } from 'node:os'
import { isAbsolute, join } from 'node:path'

const configuredPort = process.env.OPEN_NVIM_PORT
if (configuredPort !== undefined && (!/^\d+$/.test(configuredPort) || Number(configuredPort) < 1 || Number(configuredPort) > 65535)) {
  console.error('OPEN_NVIM_PORT must be an integer between 1 and 65535')
  process.exit(1)
}

const OCTET_RE = /^(?:0|[1-9]\d{0,2})$/
const HEX_GROUP_RE = /^[0-9a-f]{1,4}$/i
const IPV4_MAPPED_PREFIX = 0xffffn

function normalizeHost(raw) {
  const trimmed = String(raw || '').trim().toLowerCase()
  return trimmed.startsWith('[') && trimmed.endsWith(']') ? trimmed.slice(1, -1) : trimmed
}

function parseIpv4Octets(raw) {
  const parts = raw.split('.')
  if (parts.length !== 4) return null
  const octets = []
  for (const part of parts) {
    if (!OCTET_RE.test(part)) return null
    const value = Number(part)
    if (value < 0 || value > 255) return null
    octets.push(value)
  }
  return octets
}

function octetsToUint32(octets) {
  return ((octets[0] << 24) | (octets[1] << 16) | (octets[2] << 8) | octets[3]) >>> 0
}

function parseIpv6BigInt(raw) {
  const zoneIdx = raw.indexOf('%')
  const addr = zoneIdx >= 0 ? raw.slice(0, zoneIdx) : raw
  if (!addr || !addr.includes(':')) return null
  const dblParts = addr.split('::')
  if (dblParts.length > 2) return null

  const parseSide = (side, allowEmbeddedV4) => {
    if (!side) return []
    const items = side.split(':')
    const words = []
    for (let i = 0; i < items.length; i++) {
      const item = items[i]
      if (allowEmbeddedV4 && i === items.length - 1 && item.includes('.')) {
        const octets = parseIpv4Octets(item)
        if (!octets) return null
        words.push((octets[0] << 8) | octets[1], (octets[2] << 8) | octets[3])
      }
      else {
        if (!HEX_GROUP_RE.test(item)) return null
        words.push(parseInt(item, 16))
      }
    }
    return words
  }

  const hasDbl = dblParts.length === 2
  const left = parseSide(dblParts[0], !hasDbl)
  const right = hasDbl ? parseSide(dblParts[1], true) : []
  if (!left || !right) return null
  if (hasDbl ? left.length + right.length >= 8 : left.length !== 8) return null

  const zeros = 8 - left.length - right.length
  let acc = 0n
  for (const word of [...left, ...Array(zeros).fill(0), ...right]) {
    acc = (acc << 16n) | BigInt(word)
  }
  return acc
}

function parseNormalizedIp(raw) {
  if (!raw) return null
  const trimmed = normalizeHost(raw)
  if (!trimmed) return null
  const octets = parseIpv4Octets(trimmed)
  if (octets) return { kind: 'v4', value: octetsToUint32(octets), octets }

  const v6 = parseIpv6BigInt(trimmed)
  if (v6 === null) return null
  if ((v6 >> 32n) === IPV4_MAPPED_PREFIX) {
    const v4 = Number(v6 & 0xffffffffn)
    return {
      kind: 'v4',
      value: v4,
      octets: [(v4 >>> 24) & 255, (v4 >>> 16) & 255, (v4 >>> 8) & 255, v4 & 255],
    }
  }
  return { kind: 'v6', value: v6 }
}

function ipv4CidrMask(prefix) {
  return prefix === 0 ? 0 : (0xffffffff << (32 - prefix)) >>> 0
}

function ipv6CidrMask(prefix) {
  return prefix === 0 ? 0n : ((1n << 128n) - 1n) ^ ((1n << BigInt(128 - prefix)) - 1n)
}

function parseAllowRule(token) {
  if (token.includes('/')) {
    const parts = token.split('/')
    if (parts.length !== 2 || !/^\d+$/.test(parts[1])) return null
    const prefix = Number(parts[1])
    const octets = parseIpv4Octets(parts[0])
    if (octets) {
      if (prefix < 0 || prefix > 32) return null
      const mask = ipv4CidrMask(prefix)
      return { kind: 'v4-cidr', network: (octetsToUint32(octets) & mask) >>> 0, mask }
    }
    const v6 = parseIpv6BigInt(parts[0])
    if (v6 === null || prefix < 0 || prefix > 128) return null
    if ((v6 >> 32n) === IPV4_MAPPED_PREFIX && prefix >= 96) {
      const v4 = Number(v6 & 0xffffffffn)
      const mask = ipv4CidrMask(prefix - 96)
      return { kind: 'v4-cidr', network: (v4 & mask) >>> 0, mask }
    }
    const mask = ipv6CidrMask(prefix)
    return { kind: 'v6-cidr', network: v6 & mask, mask }
  }

  if (token.includes('*')) {
    if (!token.includes('.')) return null
    const parts = token.split('.')
    if (parts.length < 2 || parts.length > 4) return null
    if (parts.length < 4 && parts[parts.length - 1] !== '*') return null
    const pattern = []
    for (const seg of parts) {
      if (seg === '*') pattern.push(null)
      else {
        if (!OCTET_RE.test(seg)) return null
        const n = Number(seg)
        if (n < 0 || n > 255) return null
        pattern.push(n)
      }
    }
    while (pattern.length < 4) pattern.push(null)
    return { kind: 'v4-wildcard', pattern }
  }

  const parsed = parseNormalizedIp(token)
  if (!parsed) return null
  return parsed.kind === 'v4'
    ? { kind: 'v4-cidr', network: parsed.value, mask: 0xffffffff }
    : { kind: 'v6-cidr', network: parsed.value, mask: ipv6CidrMask(128) }
}

function parseIpAllowlist(raw) {
  const tokens = (raw ?? '').split(/[\s,]+/).map((s) => s.trim()).filter(Boolean)
  const rawRules = []
  const invalid = []
  const rules = []
  let allowAll = false

  for (const token of tokens) {
    if (token === '*') {
      allowAll = true
      rawRules.push(token)
      continue
    }
    const parsed = parseAllowRule(token)
    if (!parsed) {
      invalid.push(token)
      continue
    }
    rawRules.push(token)
    rules.push(parsed)
  }

  return {
    rawRules,
    invalid,
    allowAll,
    isAllowed(remoteAddress) {
      const client = parseNormalizedIp(remoteAddress)
      if (!client) return false
      if (client.kind === 'v4' ? client.octets[0] === 127 : client.value === 1n) return true
      if (allowAll) return true
      for (const rule of rules) {
        if (rule.kind === 'v4-cidr' && client.kind === 'v4') {
          if (((client.value & rule.mask) >>> 0) === rule.network) return true
        }
        else if (rule.kind === 'v4-wildcard' && client.kind === 'v4') {
          if (rule.pattern.every((expected, i) => expected === null || expected === client.octets[i])) return true
        }
        else if (rule.kind === 'v6-cidr' && client.kind === 'v6') {
          if ((client.value & rule.mask) === rule.network) return true
        }
      }
      return false
    },
  }
}

const rawAllowIps = process.env.OPEN_NVIM_ALLOW_IPS ?? process.env.VV_ALLOW_IPS
const allowlist = parseIpAllowlist(rawAllowIps)
if (allowlist.invalid.length) {
  console.error(`open-nvim server: ignored invalid allowlist entries: ${allowlist.invalid.join(', ')}`)
}

let port = configuredPort === undefined ? 43123 : Number(configuredPort)
const lastPort = configuredPort === undefined ? 43132 : port
let lastRequest = 0

const server = createServer((req, res) => {
  if (!allowlist.isAllowed(req.socket.remoteAddress)) {
    res.writeHead(403, { 'Cache-Control': 'no-store' }).end('Forbidden')
    return
  }
  res.setHeader('Access-Control-Allow-Origin', '*')
  res.setHeader('Cache-Control', 'no-store')

  const url = new URL(req.url || '/', `http://127.0.0.1:${port}`)
  if (req.method === 'GET' && url.pathname === '/open-nvim' && !url.search) {
    res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8' }).end('source-open-server-v1')
    return
  }

  if (req.method === 'OPTIONS' && url.pathname === '/open-nvim') {
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST')
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type')
    if (req.headers['access-control-request-private-network'] === 'true') res.setHeader('Access-Control-Allow-Private-Network', 'true')
    res.writeHead(204).end()
    return
  }

  if (
    url.pathname !== '/open-nvim' || !['GET', 'POST'].includes(req.method)
    || (req.method === 'POST' && req.headers['content-type'] !== 'application/json')
  ) {
    res.writeHead(403).end('Forbidden')
    return
  }

  if (Date.now() - lastRequest < 150) {
    res.writeHead(429).end('Too many requests')
    return
  }
  lastRequest = Date.now()

  const open = (value) => {
    if (!value || typeof value !== 'object') {
      res.writeHead(400).end('Invalid request')
      return
    }

    const file = value.file ?? value.path
    const number = (v, fallback) =>
      v === undefined || v === null
        ? fallback
        : typeof v === 'number'
        ? v
        : typeof v === 'string' && /^\d+$/.test(v)
        ? Number(v)
        : NaN

    const line = number(value.line, 1)
    const rawEndLine = value.endLine ?? value.end_line
    const endLine = rawEndLine === undefined || rawEndLine === null ? null : number(rawEndLine, NaN)
    const column = number(value.column, 1)

    if (
      typeof file !== 'string' || !isAbsolute(file) || file.includes('\0')
      || !Number.isSafeInteger(line) || line < 1 || line > 10000000
      || !Number.isSafeInteger(column) || column < 1 || column > 10000000
      || (endLine !== null && (!Number.isSafeInteger(endLine) || endLine < line || endLine > 10000000))
    ) {
      res.writeHead(400).end('Invalid file, line, endLine or column')
      return
    }
    const lineSpec = endLine !== null && endLine > line ? `${line}-${endLine}` : `${line}`
    const child = spawn(join(homedir(), '.local/bin/open-nvim'), [`${file}:${lineSpec}:${column}`], { env: { ...process.env, NVIM: '' } })
    let output = ''
    child.stdout.on('data', (chunk) => {
      output += chunk
    })
    child.stderr.on('data', (chunk) => {
      output += chunk
    })
    child.on('error', (error) => {
      if (!res.writableEnded) res.writeHead(500).end(error.message)
    })
    child.on('close', (code) => {
      if (!res.writableEnded) res.writeHead(code === 0 ? 200 : 500, { 'Content-Type': 'text/plain; charset=utf-8' }).end(output)
    })
  }

  if (req.method === 'GET') {
    const endLine = url.searchParams.get('endLine') ?? url.searchParams.get('end_line')
    open({
      file: url.searchParams.get('file'),
      line: url.searchParams.get('line'),
      ...(endLine !== null ? { endLine } : {}),
      column: url.searchParams.get('column'),
    })
    return
  }

  let body = ''
  req.setEncoding('utf8')

  req.on('data', (chunk) => {
    body += chunk
    if (body.length > 8192) req.destroy()
  })
  req.on('end', () => {
    try {
      open(JSON.parse(body))
    }
    catch {
      if (!res.writableEnded) res.writeHead(400).end('Invalid JSON')
    }
  })
})

server.on('error', (error) => {
  if (error.code === 'EADDRINUSE' && port < lastPort) {
    port++
    server.listen(port, '::')
    return
  }
  console.error(`open-nvim server: ${error.message}`)
  process.exitCode = 1
})

function collectNetworkUrls(listenPort, allow) {
  if (!allow.rawRules.length) return []
  const all = []
  const seen = new Set()
  for (const entries of Object.values(networkInterfaces())) {
    for (const nic of entries ?? []) {
      if (nic.family !== 'IPv4' || nic.internal || !nic.address) continue
      if (seen.has(nic.address)) continue
      seen.add(nic.address)
      all.push(nic.address)
    }
  }
  const matched = all.filter((ip) => allow.isAllowed(ip))
  return (matched.length ? matched : all).map((ip) => `http://${ip}:${listenPort}/open-nvim`)
}

const allowSummary = allowlist.rawRules.length
  ? allowlist.allowAll
    ? 'Allowed IPs: loopback, any (*)'
    : `Allowed IPs: loopback, ${allowlist.rawRules.join(', ')}`
  : 'Allowed IPs: loopback only (set OPEN_NVIM_ALLOW_IPS)'

server.listen(port, '::', () => {
  console.log(`open-nvim server: http://127.0.0.1:${port}/open-nvim`)
  for (const netUrl of collectNetworkUrls(port, allowlist)) {
    console.log(`  Network: ${netUrl}`)
  }
  console.log(`  ${allowSummary}`)
})
