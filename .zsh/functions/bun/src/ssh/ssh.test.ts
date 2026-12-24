import { afterEach, describe, expect, test } from 'bun:test'
import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readlinkSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { listSshHosts } from './config'
import {
  REMOTE_DOWNLOAD_TAR_SCRIPT,
  REMOTE_PRELUDE,
  REMOTE_PROBE_SCRIPT,
  REMOTE_UPLOAD_TAR_SCRIPT,
  buildLocalTarCommand,
  buildRemoteCmd,
  cleanTrailingSlashes,
  ensureTrailingSlash,
  hexEncode,
  parsePickHostResult,
  parseProbeOutput,
  planUpload,
  resolveDownloadTargetDir,
  safeScpLocalPath,
} from './transfer'

const tempDirs: string[] = []

function makeTempDir(prefix = 'fscp-test-'): string {
  const dir = mkdtempSync(join(tmpdir(), prefix))
  tempDirs.push(dir)
  return dir
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!
    try {
      Bun.spawnSync(['chmod', '-R', 'u+w', dir])
      rmSync(dir, { recursive: true, force: true })
    }
    catch {
      // 忽略清理异常
    }
  }
})

describe('listSshHosts', () => {
  test('递归展开 Include、兼容多种 OpenSSH 语法、防循环并保序去重', () => {
    const fakeHome = makeTempDir('ssh-cfg-')
    mkdirSync(join(fakeHome, '.ssh/config.d'), { recursive: true })
    mkdirSync(join(fakeHome, '.ssh/extra dir'), { recursive: true })
    mkdirSync(join(fakeHome, 'custom'), { recursive: true })

    writeFileSync(join(fakeHome, '.ssh/config'), [
      '# top comment',
      'Include config.d/*.conf',
      'Include "extra dir/space.conf"',
      'Include ~/custom/home.conf',
      'Include nonexistent/*.conf',
      '',
      'Host alpha beta',
      '  HostName 10.0.0.1',
      '',
      '  host indented-host',
      'Host=eq-host',
      'Host = eq-spaced-host',
      'Host\ttab-host',
      'Host web1 *.internal ?skip !deny "quoted-host" web2 # inline comment don\'t break',
      'Host alpha',
    ].join('\r\n'))

    writeFileSync(join(fakeHome, '.ssh/config.d/a.conf'), [
      'Include config.d/b.conf',
      'Host from-rel-include',
    ].join('\n'))

    writeFileSync(join(fakeHome, '.ssh/config.d/b.conf'), [
      'Include config',
      'Include config.d/a.conf',
      'Host from-nested-include',
    ].join('\n'))

    writeFileSync(join(fakeHome, '.ssh/extra dir/space.conf'), 'Host from-space-include\n')
    writeFileSync(join(fakeHome, 'custom/home.conf'), 'Host from-tilde-include\n')

    const hosts = listSshHosts(join(fakeHome, '.ssh/config'), { homeDir: fakeHome })
    expect(hosts).toEqual([
      'from-nested-include',
      'from-rel-include',
      'from-space-include',
      'from-tilde-include',
      'alpha',
      'beta',
      'indented-host',
      'eq-host',
      'eq-spaced-host',
      'tab-host',
      'web1',
      'quoted-host',
      'web2',
    ])
  })

  test('配置文件不存在时返回空数组', () => {
    const dir = makeTempDir('ssh-missing-')
    expect(listSshHosts(join(dir, 'nope'), { homeDir: dir })).toEqual([])
  })
})

describe('remote command & cross-shell encoding', () => {
  test('所有内置远端脚本均不含单引号与反斜杠', () => {
    for (const script of [REMOTE_PRELUDE, REMOTE_UPLOAD_TAR_SCRIPT, REMOTE_DOWNLOAD_TAR_SCRIPT, REMOTE_PROBE_SCRIPT]) {
      expect(script.includes('\'')).toBe(false)
      expect(script.includes('\\')).toBe(false)
    }
  })

  test('buildRemoteCmd 拒绝包含单引号或反斜杠的 body', () => {
    expect(() => buildRemoteCmd("echo 'bad'", '/tmp')).toThrow()
    expect(() => buildRemoteCmd('echo \\n', '/tmp')).toThrow()
  })

  test('在 /bin/sh（及本机已安装的 fish）中按字节无损还原复杂路径', () => {
    const samples = [
      'simple/path',
      '~/a b/中文目录',
      'a\'b"c$d;e`f%g',
      'C:\\Users\\a\\b\\',
      'dir/trailing/',
      '~',
      '/',
      '-leading-dash',
      'col:on/path',
    ]

    const hasFish = !!Bun.which('fish')
    for (const sample of samples) {
      const cmd = buildRemoteCmd('printf "%s" "$p"', sample)
      const expected = sample === '~'
        ? process.env.HOME!
        : sample.startsWith('~/')
          ? `${process.env.HOME!}/${sample.slice(2)}`
          : sample

      const shResult = Bun.spawnSync(['/bin/sh', '-c', cmd], { stdout: 'pipe', stderr: 'pipe' })
      expect(shResult.exitCode).toBe(0)
      expect(shResult.stdout.toString()).toBe(expected)

      if (hasFish) {
        const fishResult = Bun.spawnSync(['fish', '--no-config', '-c', cmd], { stdout: 'pipe', stderr: 'pipe' })
        expect(fishResult.exitCode).toBe(0)
        expect(fishResult.stdout.toString()).toBe(expected)
      }
    }
  })

  test('hexEncode 按 UTF-8 字节输出小写十六进制', () => {
    expect(hexEncode('a/中文')).toBe('612fe4b8ade69687')
  })
})

describe('transfer planning & parsers', () => {
  test('parseProbeOutput 免疫远端启动欢迎语杂音', () => {
    const noisy = 'Welcome to server!\nLast login: today\n\n__FSCP_TYPE__=d\n__FSCP_NAME__=my-app\n'
    expect(parseProbeOutput(noisy)).toEqual({ type: 'd', name: 'my-app' })
    expect(parseProbeOutput('banner\n__FSCP_TYPE__=f\n')).toEqual({ type: 'f' })
    expect(parseProbeOutput('__FSCP_TYPE__=root\n')).toEqual({ type: 'root' })
    expect(parseProbeOutput('__FSCP_TYPE__=missing\n')).toEqual({ type: 'missing' })
    expect(parseProbeOutput('unexpected output only')).toEqual({ type: 'missing' })
  })

  test('parsePickHostResult 区分选中项、无匹配手输、取消与错误', () => {
    expect(parsePickHostResult(0, 'prod\nprod-1\n')).toEqual({ status: 'selected', host: 'prod-1' })
    expect(parsePickHostResult(0, '\nprod-1\n')).toEqual({ status: 'selected', host: 'prod-1' })
    expect(parsePickHostResult(1, 'root@10.0.0.99\n')).toEqual({ status: 'selected', host: 'root@10.0.0.99' })
    expect(parsePickHostResult(1, '\n')).toEqual({ status: 'empty' })
    expect(parsePickHostResult(130, '')).toEqual({ status: 'cancelled' })
    expect(parsePickHostResult(2, '')).toEqual({ status: 'error', exitCode: 2 })
  })

  test('planUpload：无冲突纯文件走 scp，并处理 - / : 前缀与远端尾斜杠', () => {
    const plan = planUpload({
      baseDir: '.',
      selectedPaths: ['-dash.txt', 'colon:dir/ok.txt', '/abs/file.txt'],
      remoteDest: '~/uploads',
      isDirectory: () => false,
    })

    expect(plan).toEqual({
      mode: 'scp',
      localPaths: ['./-dash.txt', './colon:dir/ok.txt', '/abs/file.txt'],
      remoteDest: '~/uploads/',
    })
  })

  test('planUpload：跨子目录同名普通文件自动切换 tar 保留目录结构', () => {
    const workDir = makeTempDir('dup-plan-')
    const plan = planUpload({
      baseDir: workDir,
      selectedPaths: [join(workDir, 'a/index.ts'), join(workDir, 'b/index.ts')],
      remoteDest: '~/dest',
      isDirectory: () => false,
    })

    expect(plan).toEqual({
      mode: 'tar',
      baseDir: resolve(workDir),
      relativePaths: ['a/index.ts', 'b/index.ts'],
      reason: 'duplicate-filenames',
    })
  })

  test('planUpload：含目录与软链时按词法计算相对路径，不解引用软链', () => {
    const root = makeTempDir('sym-plan-')
    const realBase = join(root, 'real')
    const outside = join(root, 'outside')
    const symBase = join(root, 'sym')
    mkdirSync(join(realBase, 'sub'), { recursive: true })
    mkdirSync(outside, { recursive: true })
    writeFileSync(join(outside, 'ext.txt'), 'outside')
    writeFileSync(join(realBase, 'sub/a.txt'), 'inside')
    symlinkSync(join(outside, 'ext.txt'), join(realBase, 'link_out'))
    symlinkSync('sub/a.txt', join(realBase, 'link_in'))
    symlinkSync(realBase, symBase)

    const plan = planUpload({
      baseDir: symBase,
      selectedPaths: [
        `${symBase}/sub/`,
        `${symBase}/link_out`,
        `${symBase}/link_in`,
      ],
      remoteDest: '~/out',
    })

    expect(plan).toEqual({
      mode: 'tar',
      baseDir: resolve(symBase),
      relativePaths: ['sub', 'link_out', 'link_in'],
      reason: 'directory',
    })
  })

  test('planUpload：根基准目录 / 正确计算相对路径', () => {
    const plan = planUpload({
      baseDir: '/',
      selectedPaths: ['/etc', '/var/log/a.log'],
      remoteDest: '~/backup',
      isDirectory: p => p === '/etc',
    })

    expect(plan).toEqual({
      mode: 'tar',
      baseDir: '/',
      relativePaths: ['etc', 'var/log/a.log'],
      reason: 'directory',
    })
  })

  test('路径与 tar 参数工具函数', () => {
    expect(safeScpLocalPath('-a')).toBe('./-a')
    expect(safeScpLocalPath('a:b/c')).toBe('./a:b/c')
    expect(safeScpLocalPath('./a')).toBe('./a')
    expect(safeScpLocalPath('../a')).toBe('../a')
    expect(safeScpLocalPath('/a')).toBe('/a')

    expect(ensureTrailingSlash('~')).toBe('~/')
    expect(ensureTrailingSlash('~/dir/')).toBe('~/dir/')

    expect(cleanTrailingSlashes('/var/log///')).toBe('/var/log')
    expect(cleanTrailingSlashes('///')).toBe('/')

    expect(resolveDownloadTargetDir('/tmp/out/', 'app')).toBe('/tmp/out/app')
    expect(resolveDownloadTargetDir('/', 'app')).toBe('/app')
    expect(resolveDownloadTargetDir('/tmp', '')).toBeNull()
    expect(resolveDownloadTargetDir('/tmp', '..')).toBeNull()
    expect(resolveDownloadTargetDir('/tmp', 'a/b')).toBeNull()

    expect(buildLocalTarCommand('/base', ['sub'], true)).toEqual({
      cmd: ['tar', '--no-xattrs', '--no-mac-metadata', '-cf', '-', '-C', '/base', '--', 'sub'],
      env: { COPYFILE_DISABLE: '1' },
    })
    expect(buildLocalTarCommand('/base', ['sub'], false)).toEqual({
      cmd: ['tar', '-cf', '-', '-C', '/base', '--', 'sub'],
      env: {},
    })
  })
})

describe('fscp CLI end-to-end (isolated mock ssh/scp/fzf)', () => {
  const entryScript = resolve(import.meta.dir, 'index.ts')

  function setupMockBin(root: string): string {
    const mockBin = join(root, 'mock_bin')
    mkdirSync(mockBin, { recursive: true })

    const fzfPath = join(mockBin, 'fzf')
    writeFileSync(fzfPath, `#!/usr/bin/env bash
set -euo pipefail
step_file="$MOCK_FZF_DIR/counter"
n=1
if [ -f "$step_file" ]; then n=$(( $(cat "$step_file") + 1 )); fi
printf '%s\n' "$n" > "$step_file"
cat > "$MOCK_FZF_DIR/step.$n.in"
printf '%s\n' "$*" > "$MOCK_FZF_DIR/step.$n.args"
if [ -f "$MOCK_FZF_DIR/step.$n.out" ]; then cat "$MOCK_FZF_DIR/step.$n.out"; fi
rc=0
if [ -f "$MOCK_FZF_DIR/step.$n.rc" ]; then rc=$(cat "$MOCK_FZF_DIR/step.$n.rc"); fi
exit "$rc"
`)
    chmodSync(fzfPath, 0o755)

    const sshPath = join(mockBin, 'ssh')
    writeFileSync(sshPath, `#!/usr/bin/env bash
set -euo pipefail
host_arg="$1"
shift
cmd_str="$*"
printf 'HOST=%s CMD=%s\n' "$host_arg" "$cmd_str" >> "$MOCK_SSH_LOG"
if [ -n "\${MOCK_SSH_BANNER:-}" ] && [[ "$cmd_str" == *"__FSCP_TYPE__"* ]]; then
  printf '%s\n' "$MOCK_SSH_BANNER"
fi
if [ -n "\${MOCK_SSH_FAIL_TAR:-}" ] && [[ "$cmd_str" == *"tar -cf"* ]]; then
  echo "simulated remote tar failure" >&2
  exit 2
fi
shell_bin="\${MOCK_REMOTE_SHELL:-/bin/sh}"
if [[ "$shell_bin" == *"fish"* ]]; then
  HOME="$MOCK_REMOTE_HOME" "$shell_bin" --no-config -c "$cmd_str"
else
  HOME="$MOCK_REMOTE_HOME" "$shell_bin" -c "$cmd_str"
fi
`)
    chmodSync(sshPath, 0o755)

    const scpPath = join(mockBin, 'scp')
    writeFileSync(scpPath, `#!/usr/bin/env bash
printf '%s\n' "$@" > "$MOCK_SCP_ARGS"
exit 0
`)
    chmodSync(scpPath, 0o755)

    return mockBin
  }

  function runFscpCli(opts: {
    caseDir: string
    mockBin: string
    baseDir: string
    stdinText?: string
    cwd?: string
    extraEnv?: Record<string, string>
  }) {
    const fzfDir = join(opts.caseDir, 'fzf')
    const remoteHome = join(opts.caseDir, 'remote_home')
    mkdirSync(fzfDir, { recursive: true })
    mkdirSync(remoteHome, { recursive: true })

    return Bun.spawnSync(['bun', 'run', entryScript, 'fscp', opts.baseDir], {
      cwd: opts.cwd,
      stdin: Buffer.from(opts.stdinText ?? ''),
      stdout: 'pipe',
      stderr: 'pipe',
      env: {
        ...process.env,
        PATH: `${opts.mockBin}:${process.env.PATH ?? ''}`,
        MOCK_FZF_DIR: fzfDir,
        MOCK_SSH_LOG: join(opts.caseDir, 'ssh.log'),
        MOCK_SCP_ARGS: join(opts.caseDir, 'scp.args'),
        MOCK_REMOTE_HOME: remoteHome,
        ...opts.extraEnv,
      },
    })
  }

  test('Upload 目录+软链+xattr+.gitignore+node_modules 过滤+fish 远端+手输主机', () => {
    const root = makeTempDir('e2e-upload-')
    const mockBin = setupMockBin(root)
    const caseDir = join(root, 'case')
    const realBase = join(caseDir, 'real_base')
    const outside = join(caseDir, 'outside')
    const symBase = join(caseDir, 'sym_base')
    const fzfDir = join(caseDir, 'fzf')

    mkdirSync(join(realBase, 'dist'), { recursive: true })
    mkdirSync(join(realBase, 'sub'), { recursive: true })
    mkdirSync(join(realBase, 'node_modules/pkg'), { recursive: true })
    mkdirSync(join(realBase, 'packages/web/node_modules/pkg'), { recursive: true })
    mkdirSync(join(realBase, '.git'), { recursive: true })
    mkdirSync(outside, { recursive: true })
    mkdirSync(fzfDir, { recursive: true })

    writeFileSync(join(realBase, '.gitignore'), 'dist/\n.env\nnode_modules/\n')
    writeFileSync(join(realBase, '.env'), 'SECRET=1\n')
    writeFileSync(join(realBase, 'dist/app.js'), 'console.log(1)\n')
    writeFileSync(join(realBase, 'sub/hello.txt'), 'sub-file')
    writeFileSync(join(outside, 'ext.txt'), 'outside-file')
    writeFileSync(join(realBase, 'node_modules/pkg/x.js'), 'nm')
    writeFileSync(join(realBase, 'packages/web/node_modules/pkg/y.js'), 'nm2')

    if (process.platform === 'darwin') {
      Bun.spawnSync(['xattr', '-w', 'com.apple.quarantine', '0081;00000000;Safari;', join(realBase, 'sub/hello.txt')])
    }

    symlinkSync(join(outside, 'ext.txt'), join(realBase, 'link_out'))
    symlinkSync('sub/hello.txt', join(realBase, 'link_in'))
    symlinkSync(realBase, symBase)

    writeFileSync(join(fzfDir, 'step.1.out'), '^ Upload (Local -> Remote)\n')
    writeFileSync(join(fzfDir, 'step.2.out'), [
      `${symBase}/sub/`,
      `${symBase}/link_out`,
      `${symBase}/link_in`,
      `${symBase}/dist/app.js`,
    ].join('\n') + '\n')
    writeFileSync(join(fzfDir, 'step.3.out'), 'root@10.0.0.99\n')
    writeFileSync(join(fzfDir, 'step.3.rc'), '1\n')

    const fishBin = Bun.which('fish')
    const result = runFscpCli({
      caseDir,
      mockBin,
      baseDir: symBase,
      stdinText: '~/upload dir/中文\'测试\n',
      extraEnv: fishBin ? { MOCK_REMOTE_SHELL: fishBin } : {},
    })

    expect(result.exitCode).toBe(0)

    const fdFeed = readFileSync(join(fzfDir, 'step.2.in'), 'utf8')
    expect(fdFeed).toContain('.env')
    expect(fdFeed).toContain('dist/app.js')
    expect(fdFeed).toContain('node_modules/')
    expect(fdFeed).not.toContain('node_modules/pkg/x.js')
    expect(fdFeed).not.toContain('packages/web/node_modules/pkg/y.js')
    expect(fdFeed).not.toContain('/.git/')

    const remoteDest = join(caseDir, 'remote_home', 'upload dir', '中文\'测试')
    expect(readFileSync(join(remoteDest, 'sub/hello.txt'), 'utf8')).toBe('sub-file')
    expect(readFileSync(join(remoteDest, 'dist/app.js'), 'utf8')).toBe('console.log(1)\n')
    expect(existsSync(join(remoteDest, 'sub/._hello.txt'))).toBe(false)
    expect(lstatSync(join(remoteDest, 'link_out')).isSymbolicLink()).toBe(true)
    expect(readlinkSync(join(remoteDest, 'link_out'))).toBe(join(outside, 'ext.txt'))
    expect(lstatSync(join(remoteDest, 'link_in')).isSymbolicLink()).toBe(true)
    expect(readlinkSync(join(remoteDest, 'link_in'))).toBe('sub/hello.txt')
    expect(readFileSync(join(caseDir, 'ssh.log'), 'utf8')).toContain('HOST=root@10.0.0.99')
  })

  test('Upload 纯文件安全 scp 参数与跨子目录重名自动切 tar', () => {
    const root = makeTempDir('e2e-upload-files-')
    const mockBin = setupMockBin(root)

    // 纯文件无重名 -> scp
    const c1 = join(root, 'c1')
    mkdirSync(join(c1, 'work/colon:dir'), { recursive: true })
    mkdirSync(join(c1, 'fzf'), { recursive: true })
    writeFileSync(join(c1, 'work/-dash.txt'), '1')
    writeFileSync(join(c1, 'work/colon:dir/ok.txt'), '2')
    writeFileSync(join(c1, 'fzf/step.1.out'), '^ Upload (Local -> Remote)\n')
    writeFileSync(join(c1, 'fzf/step.2.out'), '-dash.txt\ncolon:dir/ok.txt\n')
    writeFileSync(join(c1, 'fzf/step.3.out'), '\nmyhost\n')

    const r1 = runFscpCli({ caseDir: c1, mockBin, baseDir: '.', cwd: join(c1, 'work'), stdinText: '~/uploads\n' })
    expect(r1.exitCode).toBe(0)
    expect(readFileSync(join(c1, 'scp.args'), 'utf8').trim().split('\n')).toEqual([
      '--',
      './-dash.txt',
      './colon:dir/ok.txt',
      'myhost:~/uploads/',
    ])

    // 跨子目录同名 -> 自动切 tar
    const c2 = join(root, 'c2')
    mkdirSync(join(c2, 'work/a'), { recursive: true })
    mkdirSync(join(c2, 'work/b'), { recursive: true })
    mkdirSync(join(c2, 'fzf'), { recursive: true })
    writeFileSync(join(c2, 'work/a/index.ts'), 'from-a')
    writeFileSync(join(c2, 'work/b/index.ts'), 'from-b')
    writeFileSync(join(c2, 'fzf/step.1.out'), '^ Upload (Local -> Remote)\n')
    writeFileSync(join(c2, 'fzf/step.2.out'), `${join(c2, 'work/a/index.ts')}\n${join(c2, 'work/b/index.ts')}\n`)
    writeFileSync(join(c2, 'fzf/step.3.out'), '\nmyhost\n')

    const r2 = runFscpCli({ caseDir: c2, mockBin, baseDir: join(c2, 'work'), stdinText: '~/dup_out\n' })
    expect(r2.exitCode).toBe(0)
    expect(r2.stderr.toString()).toContain('duplicate filenames detected')
    expect(readFileSync(join(c2, 'remote_home/dup_out/a/index.ts'), 'utf8')).toBe('from-a')
    expect(readFileSync(join(c2, 'remote_home/dup_out/b/index.ts'), 'utf8')).toBe('from-b')
  })

  test('Download 顶层软链目录+尾斜杠+stdout banner、根目录拒绝、失败清理与单文件 scp', () => {
    const root = makeTempDir('e2e-download-')
    const mockBin = setupMockBin(root)

    // 1. 软链目录 + 尾斜杠 + banner 杂音 + 只读子目录 + 内部软链
    const c1 = join(root, 'c1')
    const localDest = join(c1, 'local_dest')
    const releaseV2 = join(c1, 'remote_home/releases/v2')
    mkdirSync(localDest, { recursive: true })
    mkdirSync(join(releaseV2, 'ro_sub'), { recursive: true })
    mkdirSync(join(c1, 'fzf'), { recursive: true })
    writeFileSync(join(releaseV2, 'app.txt'), 'v2-data')
    writeFileSync(join(releaseV2, 'ro_sub/r.txt'), 'ro-data')
    symlinkSync('app.txt', join(releaseV2, 'inner_link'))
    chmodSync(join(releaseV2, 'ro_sub'), 0o555)
    symlinkSync(releaseV2, join(c1, 'remote_home/current'))

    writeFileSync(join(c1, 'fzf/step.1.out'), 'v Download (Remote -> Local)\n')
    writeFileSync(join(c1, 'fzf/step.2.out'), '\nmyhost\n')
    writeFileSync(join(c1, 'fzf/step.3.out'), `${localDest}\n`)

    const r1 = runFscpCli({
      caseDir: c1,
      mockBin,
      baseDir: localDest,
      stdinText: '~/current/\n',
      extraEnv: { MOCK_SSH_BANNER: 'Welcome banner!' },
    })
    expect(r1.exitCode).toBe(0)
    expect(lstatSync(join(localDest, 'current')).isDirectory()).toBe(true)
    expect(lstatSync(join(localDest, 'current')).isSymbolicLink()).toBe(false)
    expect(readFileSync(join(localDest, 'current/app.txt'), 'utf8')).toBe('v2-data')
    expect(readFileSync(join(localDest, 'current/ro_sub/r.txt'), 'utf8')).toBe('ro-data')
    expect(lstatSync(join(localDest, 'current/inner_link')).isSymbolicLink()).toBe(true)
    expect(readlinkSync(join(localDest, 'current/inner_link'))).toBe('app.txt')

    // 2. 拒绝下载根目录 /
    const c2 = join(root, 'c2')
    mkdirSync(join(c2, 'local_dest'), { recursive: true })
    mkdirSync(join(c2, 'fzf'), { recursive: true })
    writeFileSync(join(c2, 'fzf/step.1.out'), 'v Download (Remote -> Local)\n')
    writeFileSync(join(c2, 'fzf/step.2.out'), '\nmyhost\n')
    writeFileSync(join(c2, 'fzf/step.3.out'), `${join(c2, 'local_dest')}\n`)
    const r2 = runFscpCli({ caseDir: c2, mockBin, baseDir: join(c2, 'local_dest'), stdinText: '/\n' })
    expect(r2.exitCode).toBe(1)
    expect(r2.stderr.toString()).toContain('refusing to download remote root directory')

    // 3. 远端 tar 失败时清理新建空目录并返回 1
    const c3 = join(root, 'c3')
    mkdirSync(join(c3, 'local_dest'), { recursive: true })
    mkdirSync(join(c3, 'remote_home/faildir'), { recursive: true })
    mkdirSync(join(c3, 'fzf'), { recursive: true })
    writeFileSync(join(c3, 'fzf/step.1.out'), 'v Download (Remote -> Local)\n')
    writeFileSync(join(c3, 'fzf/step.2.out'), '\nmyhost\n')
    writeFileSync(join(c3, 'fzf/step.3.out'), `${join(c3, 'local_dest')}\n`)
    const r3 = runFscpCli({
      caseDir: c3,
      mockBin,
      baseDir: join(c3, 'local_dest'),
      stdinText: '~/faildir/\n',
      extraEnv: { MOCK_SSH_FAIL_TAR: '1' },
    })
    expect(r3.exitCode).toBe(1)
    expect(existsSync(join(c3, 'local_dest/faildir'))).toBe(false)

    // 4. 下载单文件清理尾斜杠并传安全 scp 参数
    const c4 = join(root, 'c4')
    mkdirSync(join(c4, 'local_base/out'), { recursive: true })
    mkdirSync(join(c4, 'remote_home'), { recursive: true })
    mkdirSync(join(c4, 'fzf'), { recursive: true })
    writeFileSync(join(c4, 'remote_home/notes.txt'), 'note')
    writeFileSync(join(c4, 'fzf/step.1.out'), 'v Download (Remote -> Local)\n')
    writeFileSync(join(c4, 'fzf/step.2.out'), '\nmyhost\n')
    writeFileSync(join(c4, 'fzf/step.3.out'), 'out\n')
    const r4 = runFscpCli({
      caseDir: c4,
      mockBin,
      baseDir: '.',
      cwd: join(c4, 'local_base'),
      stdinText: '~/notes.txt/\n',
    })
    expect(r4.exitCode).toBe(0)
    expect(readFileSync(join(c4, 'scp.args'), 'utf8').trim().split('\n')).toEqual([
      '--',
      'myhost:~/notes.txt',
      './out/',
    ])
  })

  test('fzf 退出码处理：1 告警、130 静默取消、2 报错退出', () => {
    const root = makeTempDir('e2e-fzf-rc-')
    const mockBin = setupMockBin(root)

    // exit 1 -> warning + exit 0
    const c1 = join(root, 'c1')
    mkdirSync(join(c1, 'work'), { recursive: true })
    mkdirSync(join(c1, 'fzf'), { recursive: true })
    writeFileSync(join(c1, 'fzf/step.1.rc'), '1\n')
    const r1 = runFscpCli({ caseDir: c1, mockBin, baseDir: join(c1, 'work') })
    expect(r1.exitCode).toBe(0)
    expect(r1.stderr.toString()).toContain('no matching item selected')

    // exit 130 -> silent + exit 0
    const c2 = join(root, 'c2')
    mkdirSync(join(c2, 'work'), { recursive: true })
    mkdirSync(join(c2, 'fzf'), { recursive: true })
    writeFileSync(join(c2, 'fzf/step.1.rc'), '130\n')
    const r2 = runFscpCli({ caseDir: c2, mockBin, baseDir: join(c2, 'work') })
    expect(r2.exitCode).toBe(0)
    expect(r2.stderr.toString()).toBe('')

    // exit 2 -> error + exit 1
    const c3 = join(root, 'c3')
    mkdirSync(join(c3, 'work'), { recursive: true })
    mkdirSync(join(c3, 'fzf'), { recursive: true })
    writeFileSync(join(c3, 'fzf/step.1.rc'), '2\n')
    const r3 = runFscpCli({ caseDir: c3, mockBin, baseDir: join(c3, 'work') })
    expect(r3.exitCode).toBe(1)
    expect(r3.stderr.toString()).toContain('fzf failed (exit 2)')
  })
})
