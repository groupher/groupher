import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, realpathSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { spawnSync } from 'node:child_process'
import test from 'node:test'

const script = resolve('scripts/ci/prepare-playwright.sh')
function prepare({ cached = false, fail = false, ci = true, empty = false, badPath = false, publish = true, invalid = false } = {}) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'playwright-apt-')))
  try {
    mkdirSync(join(root, 'bin'))
    mkdirSync(join(root, 'groupher-playwright-apt'))
    mkdirSync(join(root, 'other'))
    writeFileSync(join(root, 'output'), '')
    if (cached) writeFileSync(join(root, 'groupher-playwright-apt/font_1.2_all.deb'), 'verified-by-apt')
    const hash = createHash('sha256').update('verified-by-apt').digest('hex')
    const fields = 'Package: font\nVersion: 1.2\nArchitecture: all'
    for (const [command, metadata] of [
      ['dpkg-deb', fields],
      ['apt-cache', `${fields}\nSHA256: ${invalid ? 'bad' : hash}`],
    ]) {
      writeFileSync(join(root, 'bin', command), `#!/usr/bin/env bash
printf '%s\\n' "${metadata}"
`, { mode: 0o755 })
    }
    writeFileSync(join(root, 'bin/sudo'), `#!/usr/bin/env bash
printf '%s\\n' "$*" >> "$MOCK_ROOT/sudo"
if [ "$1" = tee ]; then cat >> "$MOCK_ROOT/config"; fi
`, { mode: 0o755 })
    writeFileSync(join(root, 'bin/pnpm'), `#!/usr/bin/env bash
printf '%s\\n' "$*" >> "$MOCK_ROOT/pnpm"
if [ "$MOCK_FAIL" = true ]; then exit 17; fi
if [ "$MOCK_EMPTY" != true ]; then printf 'verified-by-apt' > "$PLAYWRIGHT_APT_CACHE/font_1.2_all.deb"; fi
`, { mode: 0o755 })
    const result = spawnSync('bash', [script], {
      encoding: 'utf8',
      env: { ...process.env, PATH: `${join(root, 'bin')}:${process.env.PATH}`, MOCK_ROOT: root, MOCK_FAIL: String(fail), MOCK_EMPTY: String(empty), GITHUB_ACTIONS: String(ci), PLAYWRIGHT_APT_PUBLISH: String(publish), RUNNER_TEMP: root, PLAYWRIGHT_APT_CACHE: join(root, badPath ? 'other' : 'groupher-playwright-apt'), GITHUB_OUTPUT: join(root, 'output') },
    })
    const read = path => { try { return readFileSync(join(root, path), 'utf8') } catch { return '' } }
    return { status: result.status, output: read('output'), sudo: read('sudo'), config: read('config'), pnpm: read('pnpm'), stdout: result.stdout }
  } finally { rmSync(root, { recursive: true, force: true }) }
}
for (const cached of [false, true]) {
  test(`${cached ? '热' : '冷'}缓存仍执行完整官方安装，保留包后才允许保存`, () => {
    const result = prepare({ cached })
    assert.equal(result.status, 0)
    assert.equal(result.pnpm.trim(), 'exec playwright install --with-deps chromium')
    assert.match(result.config, /Dir::Cache::archives/)
    assert.match(result.config, /Keep-Downloaded-Packages "true"/)
    assert.doesNotMatch(result.config, /AllowUnauthenticated|AllowInsecure|sources/)
    assert.match(result.sudo, /rm -f \/etc\/apt\/apt.conf.d\/99-groupher-playwright-cache-/)
    assert.equal(result.output, 'apt-cache-ready=true\n')
    assert.match(result.stdout, /packages=1 bytes=15/)
  })
}
test('只读命中不重复核验，安装仍完整执行', () => {
  const result = prepare({ cached: true, publish: false })
  assert.equal(result.status, 0)
  assert.equal(result.output, '')
  assert.equal(result.pnpm.trim(), 'exec playwright install --with-deps chromium')
  assert.equal(result.stdout.match(/APT restore verification/g).length, 1)
})

test('发布前丢弃无法核验的安装归档，保留正式安装结果', () => {
  const result = prepare({ invalid: true })
  assert.equal(result.status, 0)
  assert.equal(result.output, '')
  assert.match(result.stdout, /hash=1/)
})

test('安装失败传播并清理配置，不保存缓存', () => {
  const result = prepare({ fail: true })
  assert.equal(result.status, 17)
  assert.equal(result.output, '')
  assert.match(result.sudo, /rm -f/)
})
test('包为空时不保存缓存', () => {
  const result = prepare({ empty: true })
  assert.equal(result.status, 0)
  assert.equal(result.output, '')
})
test('非 GitHub Actions 环境不修改系统APT配置', () => {
  const result = prepare({ ci: false })
  assert.equal(result.status, 0)
  assert.equal(result.sudo, '')
  assert.equal(result.output, '')
})

test('缓存路径不符时保留官方冷安装，不修改系统配置', () => {
  const result = prepare({ badPath: true })
  assert.equal(result.status, 0)
  assert.equal(result.sudo, '')
  assert.equal(result.output, '')
  assert.equal(result.pnpm.trim(), 'exec playwright install --with-deps chromium')
  assert.match(result.stdout, /official cold install/)
})
