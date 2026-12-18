import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'

import {
  assertUserUIPageLocation,
  assertUserUIPath,
  assertUserUILinkHref,
  validateUserUIOperation,
  userUIScreenshotPath,
} from './local-test-browser.ts'

test('user UI navigation stays on the selected app origin and user community routes', () => {
  assert.equal(
    assertUserUIPath('/demo-one/docs/page-1', 'demo-one', 'dash'),
    'https://dash.groupher.localhost/demo-one/docs/page-1',
  )
  assert.equal(
    assertUserUIPath('/home/post', 'demo-one', 'community'),
    'https://community.groupher.localhost/home/post',
  )
  assert.equal(
    assertUserUIPath('/demo-one/', 'demo-one', 'dash'),
    'https://dash.groupher.localhost/demo-one/',
  )

  for (const path of [
    'https://evil.example/',
    '//evil.example/',
    '/other-community/docs',
    '/demo-one/%2e%2e/home',
    '/demo-one/docs?next=/home',
    '/demo-one/docs#section',
    '/demo-one\\docs',
    '/demo-one/%2f%2fevil',
  ])
    assert.throws(() => assertUserUIPath(path, 'demo-one', 'dash'))
})

test('user UI link actions reject external or out-of-scope destinations', () => {
  assert.equal(
    assertUserUILinkHref('/demo-one/docs/page-1', 'demo-one', 'community'),
    'https://community.groupher.localhost/demo-one/docs/page-1',
  )
  for (const href of [
    null,
    'https://evil.example/',
    '//evil.example/',
    '/other-community/docs',
    '/demo-one/docs?next=/home',
    '/demo-one/docs#section',
    'javascript:alert(1)',
  ])
    assert.throws(() => assertUserUILinkHref(href, 'demo-one', 'community'))
})

test('user UI page location remains on allowed app routes after each interaction', () => {
  assert.doesNotThrow(() =>
    assertUserUIPageLocation('https://dash.groupher.localhost/demo-one/docs', 'demo-one', 'dash'),
  )
  assert.doesNotThrow(() =>
    assertUserUIPageLocation(
      'https://community.groupher.localhost/home/post',
      'demo-one',
      'community',
    ),
  )
  for (const url of [
    'https://evil.example/demo-one/docs',
    'https://community.groupher.localhost/other-community/post',
    'https://dash.groupher.localhost/demo-one/docs?secret=1',
  ])
    assert.throws(() => assertUserUIPageLocation(url, 'demo-one', 'dash'))
})

test('secondary browser actions remain within their own sibling domain', () => {
  const root = 'groupher-feature.localhost'
  assert.equal(
    assertUserUIPath('/home/overview', 'demo-one', 'dash', root),
    'https://dash.groupher-feature.localhost/home/overview',
  )
  assert.throws(() =>
    assertUserUIPageLocation(
      'https://dash.groupher.localhost/home/overview',
      'demo-one',
      'dash',
      root,
    ),
  )
  assert.throws(() => assertUserUIPath('/home/overview', 'demo-one', 'dash', 'evil.example'))
})

test('worker UI operations accept only accessible locator operations and the key allowlist', () => {
  for (const operation of [
    { op: 'snapshot' },
    { op: 'navigate', path: '/demo-one/docs' },
    { op: 'click', role: 'button', name: 'Save' },
    { op: 'fill', role: 'textbox', name: 'Title', value: 'Docs' },
    { op: 'press', key: 'Enter' },
    { op: 'assert-text', text: 'Saved' },
  ] as const)
    assert.doesNotThrow(() => validateUserUIOperation(operation))

  assert.throws(() =>
    validateUserUIOperation({ op: 'click', role: 'document', name: 'x' } as never),
  )
  assert.throws(() =>
    validateUserUIOperation({ op: 'fill', role: 'button', name: 'x', value: 'y' } as never),
  )
  assert.throws(() => validateUserUIOperation({ op: 'press', key: 'Control+C' } as never))
  assert.throws(() =>
    validateUserUIOperation({ op: 'evaluate', expression: 'document.cookie' } as never),
  )
})

test('reaps only abandoned ephemeral runs with no live workers', async (t) => {
  const { mkdtemp, mkdir, writeFile, access, rm, symlink } = await import('node:fs/promises')
  const { tmpdir } = await import('node:os')
  const path = await import('node:path')
  const { cleanAbandonedBrowserRuns, registerEphemeralBrowserRun } =
    await import('./local-test-browser.ts')
  const root = await mkdtemp(path.join(tmpdir(), 'user-browsers-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  await registerEphemeralBrowserRun('running', root)
  await mkdir(path.join(root, 'manual'))
  await mkdir(path.join(root, 'abandoned', 'editor'), { recursive: true })
  await writeFile(
    path.join(root, 'abandoned', 'ephemeral.json'),
    JSON.stringify({ pid: 2147483647 }),
  )
  await writeFile(
    path.join(root, 'abandoned', 'editor', 'worker.json'),
    JSON.stringify({ pid: null }),
  )
  await mkdir(path.join(root, 'live-worker', 'editor'), { recursive: true })
  await writeFile(
    path.join(root, 'live-worker', 'ephemeral.json'),
    JSON.stringify({ pid: 2147483647 }),
  )
  await writeFile(
    path.join(root, 'live-worker', 'editor', 'worker.json'),
    JSON.stringify({ pid: process.pid }),
  )
  await mkdir(path.join(root, 'live-chrome', 'editor', 'chrome'), { recursive: true })
  await writeFile(
    path.join(root, 'live-chrome', 'ephemeral.json'),
    JSON.stringify({ pid: 2147483647 }),
  )
  await writeFile(
    path.join(root, 'live-chrome', 'editor', 'worker.json'),
    JSON.stringify({ pid: null }),
  )
  await symlink(
    `host-${process.pid}`,
    path.join(root, 'live-chrome', 'editor', 'chrome', 'SingletonLock'),
  )
  await cleanAbandonedBrowserRuns(root)
  await assert.rejects(access(path.join(root, 'abandoned')), { code: 'ENOENT' })
  await access(path.join(root, 'running'))
  await access(path.join(root, 'manual'))
  await access(path.join(root, 'live-worker'))
  await access(path.join(root, 'live-chrome'))
})

test('browser cleanup refuses symlinked runs before touching their contents', async (t) => {
  const { mkdtemp, mkdir, writeFile, readFile, rm, symlink } = await import('node:fs/promises')
  const { tmpdir } = await import('node:os')
  const path = await import('node:path')
  const { cleanUserBrowsers } = await import('./local-test-browser.ts')
  const base = await mkdtemp(path.join(tmpdir(), 'user-symlink-'))
  t.after(() => rm(base, { recursive: true, force: true }))
  const root = path.join(base, 'browsers')
  const target = path.join(base, 'unrelated')
  await mkdir(root)
  await mkdir(target)
  await writeFile(path.join(target, 'keep'), 'unchanged')
  await symlink(target, path.join(root, 'demo'))
  await assert.rejects(() => cleanUserBrowsers('demo', root), /symlinked/)
  assert.equal(await readFile(path.join(target, 'keep'), 'utf8'), 'unchanged')
})

test('browser cleanup retains a profile owned by a live Chrome process', async (t) => {
  const { mkdtemp, mkdir, writeFile, access, rm, symlink } = await import('node:fs/promises')
  const { tmpdir } = await import('node:os')
  const path = await import('node:path')
  const { cleanUserBrowsers } = await import('./local-test-browser.ts')
  const root = await mkdtemp(path.join(tmpdir(), 'user-live-profile-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const profile = path.join(root, 'demo', 'editor')
  await mkdir(path.join(profile, 'chrome'), { recursive: true })
  await writeFile(path.join(profile, 'worker.json'), JSON.stringify({ pid: null }))
  await symlink(`host-${process.pid}`, path.join(profile, 'chrome', 'SingletonLock'))
  await assert.rejects(() => cleanUserBrowsers('demo', root), /browser still owns/)
  await access(profile)
})

test('an interrupted ephemeral owner is reaped only after it exits', async (t) => {
  const { spawn } = await import('node:child_process')
  const { once } = await import('node:events')
  const { mkdtemp, mkdir, writeFile, access, rm } = await import('node:fs/promises')
  const { tmpdir } = await import('node:os')
  const path = await import('node:path')
  const { cleanAbandonedBrowserRuns } = await import('./local-test-browser.ts')
  const root = await mkdtemp(path.join(tmpdir(), 'user-interrupted-'))
  const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'])
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) child.kill()
    await rm(root, { recursive: true, force: true })
  })
  assert.ok(child.pid)
  const run = path.join(root, 'automated')
  await mkdir(path.join(run, 'editor'), { recursive: true })
  await writeFile(path.join(run, 'ephemeral.json'), JSON.stringify({ pid: child.pid }))
  await writeFile(path.join(run, 'editor', 'worker.json'), JSON.stringify({ pid: null }))
  await cleanAbandonedBrowserRuns(root)
  await access(run)
  const exited = once(child, 'exit')
  child.kill()
  await exited
  await cleanAbandonedBrowserRuns(root)
  await assert.rejects(access(run), { code: 'ENOENT' })
})

test('log filter query keys stay within the selected community route', () => {
  assert.doesNotThrow(() =>
    assertUserUIPageLocation(
      'https://dash.groupher.localhost/demo-one/logs?login=alice&after=2026-12-01T00%3A00%3A00Z',
      'demo-one',
      'dash',
    ),
  )
  for (const url of [
    'https://dash.groupher.localhost/demo-one/logs?redirect=https://example.com',
    'https://dash.groupher.localhost/other/logs?login=alice',
    'https://dash.groupher.localhost/demo-one/docs?login=alice',
  ])
    assert.throws(() => assertUserUIPageLocation(url, 'demo-one', 'dash'))
})

test('log query guard rejects wrong apps, oversized values, duplicates and typed invalid values', () => {
  assert.throws(() =>
    assertUserUIPageLocation(
      'https://community.groupher.localhost/demo-one/logs?login=alice',
      'demo-one',
      'community',
    ),
  )
  for (const query of [
    'login=' + 'a'.repeat(513),
    'login=alice&login=bob',
    'before=not-a-date',
    'before=2026-02-30T00%3A00%3A00Z',
    'before=2026-12-01',
    'jobId=01',
    'ticketId=unfinished',
    'operationRef=bad',
    'jobId=abc',
    'jobId=0',
    'jobId=2147483648',
    'jobId=1.5',
    'component=http',
    'level=debug',
  ])
    assert.throws(
      () =>
        assertUserUIPageLocation(
          'https://dash.groupher.localhost/demo-one/logs?' + query,
          'demo-one',
          'dash',
        ),
      query,
    )
  assert.doesNotThrow(() =>
    assertUserUIPageLocation(
      'https://dash.groupher.localhost/demo-one/logs?jobId=42&level=warning&component=command',
      'demo-one',
      'dash',
    ),
  )
})

test('managed browser log key allowlist matches the frontend search contract', () => {
  const contract = readFileSync(
    new URL('../../../../frontend/core/unit/DsbThread/Logger/spec.ts', import.meta.url),
    'utf8',
  )
  const guard = readFileSync(new URL('./local-test-browser.ts', import.meta.url), 'utf8')
  const keys = (source: string) =>
    [...source.matchAll(/'([^']+)'/g)].map((match) => match[1]).sort()
  const expected = contract.match(/LOG_SEARCH_KEYS = \[([\s\S]*?)\]/)?.[1]
  const actual = guard.match(/const logKeys = new Set\(\[([\s\S]*?)\]\)/)?.[1]
  assert.ok(expected)
  assert.ok(actual)
  assert.deepEqual(keys(actual), keys(expected))
})

test('managed browser log values match frontend dimension validators', async () => {
  const { isValidLogTime, validateLogSearch } = await import(
    new URL('../../../../frontend/core/unit/DsbThread/Logger/filters.ts', import.meta.url).href
  )
  const cases: Record<string, string[]> = {
    after: [
      '2026-12-01T00:00:00Z',
      '2026-12-01T00:00:00.123456Z',
      '2026-02-30T00:00:00Z',
      'invalid',
      '2026-12-01T00:00:00+08:00',
    ],
    jobId: ['1', '2147483647', '0', '-1', '1.5', '2147483648', 'abc'],
    ticketId: ['12345678-1234-1234-1234-123456789abc', 'incomplete'],
    operationRef: ['12345678-1234-1234-1234-123456789ABC', 'incomplete'],
    component: ['command', 'ticket_projection', 'http'],
    level: ['info', 'warning', 'error', 'debug'],
    login: ['测'.repeat(170) + 'ab', '测'.repeat(171)],
    httpRequestId: ['测'.repeat(170) + 'ab', '测'.repeat(171)],
  }
  for (const key of ['before', 'selectedAfter', 'selectedBefore']) cases[key] = cases.after
  for (const [key, values] of Object.entries(cases)) {
    for (const value of ['', ...values]) {
      let accepted = true
      try {
        // 路由会丢弃无效时间；浏览器守卫应与时间校验器的拒绝语义一致。
        accepted = ['after', 'before', 'selectedAfter', 'selectedBefore'].includes(key)
          ? !value || isValidLogTime(value)
          : (validateLogSearch({ [key]: value }), true)
      } catch {
        accepted = false
      }
      const location = `https://dash.groupher.localhost/demo-one/logs?${new URLSearchParams({ [key]: value })}`
      if (accepted)
        assert.doesNotThrow(
          () => assertUserUIPageLocation(location, 'demo-one', 'dash'),
          `${key}=${value}`,
        )
      else
        assert.throws(
          () => assertUserUIPageLocation(location, 'demo-one', 'dash'),
          `${key}=${value}`,
        )
    }
  }
})

test('受管 UI 截图只使用已校验身份和仓库固定目录', () => {
  assert.equal(
    userUIScreenshotPath('monitor-v3', 'owner', '/repo'),
    '/repo/.playwright/local-test-monitor-v3-owner-ui.png',
  )
  for (const value of ['../outside', 'owner/x', '', 'OWNER', 'x'.repeat(41)]) {
    assert.throws(() => userUIScreenshotPath(value, 'owner', '/repo'))
    assert.throws(() => userUIScreenshotPath('monitor-v3', value, '/repo'))
  }
})
