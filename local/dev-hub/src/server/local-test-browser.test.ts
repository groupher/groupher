import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'

import {
  assertUserUIPageLocation,
  assertUserUIPath,
  assertUserUILinkHref,
  validateUserUIOperation,
  userUIScreenshotPath,
  navigateUserUIHistory,
} from './local-test-browser.ts'

test('user UI navigation stays on the selected app origin and user community routes', () => {
  assert.equal(
    assertUserUIPath('/demo-one/docs/page-1', 'demo-one', 'workspace'),
    'https://ws.groupher.localhost/demo-one/docs/page-1',
  )
  assert.equal(
    assertUserUIPath('/home/post', 'demo-one', 'community'),
    'https://community.groupher.localhost/home/post',
  )
  assert.equal(
    assertUserUIPath('/demo-one/', 'demo-one', 'workspace'),
    'https://ws.groupher.localhost/demo-one/',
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
    assert.throws(() => assertUserUIPath(path, 'demo-one', 'workspace'))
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
    assertUserUIPageLocation(
      'https://ws.groupher.localhost/demo-one/docs',
      'demo-one',
      'workspace',
    ),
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
    'https://ws.groupher.localhost/demo-one/docs?secret=1',
  ])
    assert.throws(() => assertUserUIPageLocation(url, 'demo-one', 'workspace'))
})

test('secondary browser actions remain within their own sibling domain', () => {
  const root = 'groupher-feature.localhost'
  assert.equal(
    assertUserUIPath('/home/overview', 'demo-one', 'workspace', root),
    'https://ws.groupher-feature.localhost/home/overview',
  )
  assert.throws(() =>
    assertUserUIPageLocation(
      'https://ws.groupher.localhost/home/overview',
      'demo-one',
      'workspace',
      root,
    ),
  )
  assert.throws(() => assertUserUIPath('/home/overview', 'demo-one', 'workspace', 'evil.example'))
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

test('monitor log filters stay within the selected current community route', () => {
  assert.doesNotThrow(() =>
    assertUserUIPageLocation(
      'https://ws.groupher.localhost/demo-one/monitoring/logs?login=alice&anchor=2026-12-01T00%3A00%3A00Z',
      'demo-one',
      'workspace',
    ),
  )
  for (const url of [
    'https://ws.groupher.localhost/demo-one/monitoring/logs?redirect=https://example.com',
    'https://ws.groupher.localhost/other/monitoring/logs?login=alice',
    'https://ws.groupher.localhost/demo-one/docs?login=alice',
    'https://ws.groupher.localhost/demo-one/logs?login=alice',
  ])
    assert.throws(() => assertUserUIPageLocation(url, 'demo-one', 'workspace'))
})

test('monitor log guard rejects wrong apps, oversized, duplicate and obsolete fields', () => {
  assert.throws(() =>
    assertUserUIPageLocation(
      'https://community.groupher.localhost/demo-one/monitoring/logs?login=alice',
      'demo-one',
      'community',
    ),
  )
  for (const query of [
    'login=' + 'a'.repeat(129),
    'login=alice&login=bob',
    'day=2026-02-30',
    'anchor=not-a-date',
    'anchor=2026-02-30T00%3A00%3A00Z',
    'anchor=2026-12-01',
    'jobId=01',
    'ticketId=unfinished',
    'operationRef=bad',
    'jobId=abc',
    'jobId=0',
    'jobId=2147483648',
    'jobId=1.5',
    'after=2026-12-01T00%3A00%3A00Z',
    'before=2026-12-01T00%3A00%3A00Z',
    'component=http',
    'level=debug',
  ])
    assert.throws(
      () =>
        assertUserUIPageLocation(
          'https://ws.groupher.localhost/demo-one/monitoring/logs?' + query,
          'demo-one',
          'workspace',
        ),
      query,
    )
  assert.doesNotThrow(() =>
    assertUserUIPageLocation(
      'https://ws.groupher.localhost/demo-one/monitoring/logs?requestId=server-trace-42&level=warning&component=command',
      'demo-one',
      'workspace',
    ),
  )
})

test('managed monitor fields match the current frontend search contract', () => {
  const contract = readFileSync(
    new URL('../../../../frontend/workspace/src/features/monitor/search.ts', import.meta.url),
    'utf8',
  )
  const guard = readFileSync(new URL('./local-test-browser.ts', import.meta.url), 'utf8')
  const fields = contract.match(/export type ObservationSearch = \{([\s\S]*?)^\}/m)?.[1]
  assert.ok(fields)
  const expected = [...fields.matchAll(/^  (\w+)\?:/gm)].map((match) => match[1]).sort()
  const common = guard.match(/const MONITOR_COMMON_KEYS = new Set\(\[([\s\S]*?)\]\)/)?.[1]
  const sources = guard.match(/const MONITOR_SOURCE_KEYS = \{([\s\S]*?)^\}/m)?.[1]
  assert.ok(common && sources)
  const actual = [
    ...new Set([...`${common} ${sources}`.matchAll(/'([^']+)'/g)].map((match) => match[1])),
  ].sort()
  assert.deepEqual(actual, expected)
})

test('managed monitor values enforce current typed dimensions and bounds', () => {
  const id = '12345678-1234-1234-1234-123456789abc'
  const cases: [string, string, unknown, boolean][] = [
    ...['info', 'warning', 'error'].map(
      (value) => ['logs', 'level', value, true] as [string, string, unknown, boolean],
    ),
    ['logs', 'level', 'debug', false],
    ['logs', 'component', 'command', true],
    ['logs', 'component', 'ticket_projection', true],
    ['logs', 'component', 'http', false],
    ['logs', 'recordId', id, true],
    ['logs', 'recordId', 'incomplete', false],
    ['logs', 'login', '测'.repeat(128), true],
    ['logs', 'login', '测'.repeat(129), false],
    ['logs', 'requestId', 'server-' + 'a'.repeat(119), true],
    ['logs', 'requestId', 'a'.repeat(129), false],
    ['logs', 'day', '2026-12-01', true],
    ['logs', 'day', '2026-02-30', false],
    ['logs', 'anchor', '2026-12-01T00:00:00Z', true],
    ['logs', 'anchor', '2026-12-01T00:00:00.123456Z', true],
    ['logs', 'anchor', '2026-12-01T00:00:00+08:00', false],
    ['logs', 'anchor', '2026-02-30T00:00:00Z', false],
    ['logs', 'cursor', 'a'.repeat(2048), true],
    ['logs', 'cursor', 'a'.repeat(2049), false],
    ['api', 'status', 100, true],
    ['api', 'status', 599, true],
    ['api', 'status', 600, false],
    ['api', 'minDurationMs', 2147483647, true],
    ['api', 'minDurationMs', -1, false],
    ['api', 'minDurationMs', 2147483648, false],
    ['logs', 'status', 200, false],
  ]
  for (const [source, key, value, accepted] of cases) {
    const location = `https://ws.groupher.localhost/demo-one/monitoring/${source}?${new URLSearchParams({ [key]: JSON.stringify(value) })}`
    if (accepted)
      assert.doesNotThrow(
        () => assertUserUIPageLocation(location, 'demo-one', 'workspace'),
        `${key}=${value}`,
      )
    else
      assert.throws(
        () => assertUserUIPageLocation(location, 'demo-one', 'workspace'),
        `${key}=${value}`,
      )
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

test('受管monitor URL支持有界真实ID/快照/关联导航，拒绝重复和非合同字段', () => {
  const base = 'https://ws.groupher.localhost/demo-one/monitoring/api'
  const id = 'GPI_' + 'a'.repeat(118)
  const query = new URLSearchParams({
    view: 'records',
    recordId: id,
    recordType: 'REQUESTS',
    recordTrail: JSON.stringify([
      { id: '71', type: 'DECISIONS', scroll: 100, focusId: id, tab: 'related' },
    ]),
    recordTab: 'related',
    anchor: '2026-12-18T01:00:00.000Z',
    history: 'false',
  })
  assert.doesNotThrow(() => assertUserUIPageLocation(base + '?' + query, 'demo-one', 'workspace'))
  assert.equal(
    assertUserUIPath('/demo-one/monitoring/api?' + query, 'demo-one', 'workspace'),
    base + '?' + query,
  )
  assert.equal(
    assertUserUILinkHref(base + '?' + query, 'demo-one', 'workspace'),
    base + '?' + query,
  )
  for (const bad of [
    'recordId=x&recordId=y',
    'script=alert(1)',
    'recordType=OTHER',
    'status=700',
    'history=maybe',
    'day=2026-02-30',
    'findingId=opaque',
    'recordTrail=' +
      encodeURIComponent(
        JSON.stringify(Array.from({ length: 9 }, () => ({ id: '71', type: 'DECISIONS' }))),
      ),
    'recordTrail=' +
      encodeURIComponent(JSON.stringify([{ id: '71', type: 'DECISIONS', cookie: 'x' }])),
  ])
    assert.throws(() => assertUserUIPageLocation(base + '?' + bad, 'demo-one', 'workspace'), bad)
  assert.throws(() =>
    assertUserUIPageLocation(
      base.replace('demo-one', 'other') + '?view=records',
      'demo-one',
      'workspace',
    ),
  )
  assert.throws(() =>
    assertUserUIPageLocation(
      base.replace('api', 'logs') + '?recordId=' + id,
      'demo-one',
      'workspace',
    ),
  )
})

test('平台管理只允许具名MCP路由和查询状态，不接受外部origin或任意字段', () => {
  const location =
    'https://ws.groupher.localhost/mcp-insights?view=api&observation=' +
    encodeURIComponent(JSON.stringify({ view: 'records', recordType: 'DECISIONS', recordId: '71' }))
  assert.doesNotThrow(() => assertUserUIPageLocation(location, 'home', 'workspace'))
  assert.throws(() =>
    assertUserUIPageLocation(
      location.replace('ws.groupher', 'other.groupher'),
      'home',
      'workspace',
    ),
  )
  assert.throws(() =>
    assertUserUIPageLocation(
      location + '&redirect=https%3A%2F%2Fevil.example',
      'home',
      'workspace',
    ),
  )
  assert.throws(() =>
    assertUserUIPageLocation(location.replace('mcp-insights', 'admin'), 'home', 'workspace'),
  )
  assert.throws(() => assertUserUIPageLocation(location, 'home', 'community'))
  assert.throws(() =>
    assertUserUILinkHref(
      'https://user:secret@ws.groupher.localhost/home/overview',
      'home',
      'workspace',
    ),
  )
})

test('历史导航越界后恢复原合法页面，正常历史保留完整受控URL', async () => {
  for (const rejected of [
    'https://evil.example/home/overview',
    'https://ws.groupher.localhost/other/monitoring',
  ]) {
    let current =
      'https://ws.groupher.localhost/home/monitoring/api?recordId=GPI_a&recordType=REQUESTS'
    const before = current
    let restored = false
    const page = {
      url: () => current,
      goBack: async () => {
        current = rejected
      },
      goForward: async () => {
        current = before
        restored = true
      },
    }
    await assert.rejects(navigateUserUIHistory(page, 'back', 'home', 'workspace'))
    assert.equal(current, before)
    assert.equal(restored, true)
  }
  let current =
    'https://ws.groupher.localhost/home/monitoring/api?recordId=GPI_a&recordType=REQUESTS'
  const page = {
    url: () => current,
    goBack: async () => {
      current = 'https://ws.groupher.localhost/home/monitoring/api'
    },
    goForward: async () => null,
  }
  assert.deepEqual(await navigateUserUIHistory(page, 'back', 'home', 'workspace'), {
    url: 'https://ws.groupher.localhost/home/monitoring/api',
    moved: true,
  })
})

test('视口只允许固定档位，长记录行可用有界accessible name操作', () => {
  for (const preset of ['desktop', 'tablet', 'narrow'] as const)
    assert.doesNotThrow(() => validateUserUIOperation({ op: 'viewport', preset }))
  assert.throws(() => validateUserUIOperation({ op: 'viewport', preset: 'arbitrary' } as never))
  assert.doesNotThrow(() =>
    validateUserUIOperation({ op: 'click', role: 'button', name: 'a'.repeat(200) }),
  )
  assert.throws(() =>
    validateUserUIOperation({ op: 'click', role: 'button', name: 'a'.repeat(257) }),
  )
})

test('监控语言仅接受en/zh，主题模拟仅接受light/dark', () => {
  assert.doesNotThrow(() => assertUserUIPath('/home/monitoring/api?lang=zh', 'home', 'workspace'))
  assert.doesNotThrow(() => assertUserUIPath('/mcp-insights?view=api&lang=en', 'home', 'workspace'))
  for (const query of ['lang=fr', 'lang=zh&lang=en'])
    assert.throws(() => assertUserUIPath(`/home/monitoring?${query}`, 'home', 'workspace'))
  for (const scheme of ['light', 'dark'] as const)
    assert.doesNotThrow(() => validateUserUIOperation({ op: 'color-scheme', scheme }))
  assert.throws(() => validateUserUIOperation({ op: 'color-scheme', scheme: 'system' } as never))
})

test('API详情类型独立于列表类型，其他来源不能携带它', () => {
  assert.doesNotThrow(() =>
    assertUserUIPath(
      '/home/monitoring/api?recordType=REQUESTS&detailRecordType=DECISIONS&recordId=%22203%22&status=200',
      'home',
      'workspace',
    ),
  )
  assert.throws(() =>
    assertUserUIPath('/home/monitoring/logs?detailRecordType=DECISIONS', 'home', 'workspace'),
  )
  assert.throws(() =>
    assertUserUIPath('/home/monitoring/api?detailRecordType=BAD', 'home', 'workspace'),
  )
})
