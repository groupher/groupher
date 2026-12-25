import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { mkdtempSync, rmSync, mkdirSync, writeFileSync, existsSync, readFileSync } from 'node:fs'
import type { ClientRequest, IncomingMessage } from 'node:http'
import https, { type RequestOptions } from 'node:https'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'

import {
  buildPortlessAliases,
  PortlessManager,
  reclaimPortlessLock,
  linuxProcessIdentity,
  withPortlessLock,
  probePortlessAlias,
} from './portless.ts'
import { SERVICE_DEFINITIONS } from './services.ts'

const definitions = SERVICE_DEFINITIONS.filter(({ id }) => id === 'workspace')
const lockDirectory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-test-'))
test.after(() => rmSync(lockDirectory, { recursive: true, force: true }))
const canonicalRoute = {
  hostname: 'ws.groupher.localhost',
  port: 3005,
  pid: 0,
  url: 'https://ws.groupher.localhost',
}

function fixture(
  options: {
    running?: boolean
    owned?: boolean
    badTLS?: boolean
    badPort?: boolean
    startFails?: boolean
    untrusted?: boolean
    verifyAliases?: boolean
    badAlias?: boolean
    needsHostSync?: boolean
    verifyOnDemand?: boolean
  } = {},
) {
  let running = options.running ?? false
  let hostsSynced = false
  let routes = [{ ...canonicalRoute, port: 3103, ...(options.owned ? { pid: 123 } : {}) }]
  const calls: string[][] = []
  const manager = new PortlessManager(
    definitions.map((definition) => ({
      ...definition,
      verifyPortlessOnDemand: options.verifyOnDemand,
    })),
    {
      probe: async (ca) => running && (!ca || !options.badTLS),
      readCA: async () => 'test-ca',
      probeAlias: async () => !options.badAlias && (!options.needsHostSync || hostsSynced),
      run: async (args) => {
        calls.push(args)
        if (args[0] === 'hosts' && args[1] === 'sync') hostsSynced = true
        if (args[0] === 'proxy') {
          if (options.startFails) throw new Error('sudo requires a terminal')
          running = !options.badPort
        }
        if (args[0] === 'doctor')
          return JSON.stringify({
            stateDir: '/test',
            proxyTarget: 'https://127.0.0.1',
            mode: 'HTTPS, .localhost',
            findings: options.untrusted ? [{ status: 'warn', hint: 'Run: portless trust' }] : [],
          })
        if (args[0] === 'list') return JSON.stringify({ routes })
        if (args[0] === 'alias') {
          const hostname = args[1] === '--remove' ? args[2] : args[1]
          routes = routes.filter((route) => route.hostname !== hostname)
          if (args[1] !== '--remove') {
            routes.push({ hostname, port: Number(args[2]), pid: 0, url: `https://${hostname}` })
          }
        }
        return ''
      },
    },
    lockDirectory,
    options.verifyAliases,
  )
  return {
    manager,
    calls,
    stopProxy: () => {
      running = false
    },
  }
}

test('isolated environments require each alias to pass DNS and TLS checks', async () => {
  await fixture({ running: true, verifyAliases: true }).manager.ensure()
  await assert.rejects(
    fixture({ running: true, verifyAliases: true, badAlias: true }).manager.ensure(),
    /DNS or TLS verification failed/,
  )
})

test('explicit secondary repair synchronizes registered aliases before verifying DNS', async () => {
  const { manager, calls } = fixture({ running: true, verifyAliases: true, needsHostSync: true })
  await assert.rejects(manager.ensure(), /DNS or TLS verification failed/)
  assert.ok(!calls.some(([command]) => command === 'hosts'))
  await manager.ensure(false, true)
  const alias = calls.findIndex(([command]) => command === 'alias')
  const sync = calls.findIndex(([command]) => command === 'hosts')
  assert.ok(alias >= 0 && sync > alias)
  assert.ok(!calls.some(([command]) => command === 'trust'))

  const { manager: failing } = fixture({ running: true, verifyAliases: true, badAlias: true })
  await assert.rejects(failing.ensure(false, true), /DNS or TLS verification failed/)
})

test('a missing optional alias blocks that service without blocking Hub startup', async () => {
  const { manager } = fixture({
    running: true,
    verifyAliases: true,
    badAlias: true,
    verifyOnDemand: true,
  })
  await manager.ensure()
  await assert.rejects(manager.ensureService('workspace'), /DNS or TLS verification failed for ws/)
})

test('serializes route changes across independent managers', async () => {
  let active = 0
  let peak = 0
  await Promise.all(
    Array.from({ length: 3 }, () =>
      withPortlessLock(lockDirectory, async () => {
        active++
        peak = Math.max(peak, active)
        await new Promise((resolve) => setTimeout(resolve, 30))
        active--
      }),
    ),
  )
  assert.equal(peak, 1)
})

test('aliases use service definitions and include nested endpoints', () => {
  const aliases = buildPortlessAliases(SERVICE_DEFINITIONS)
  assert.equal(
    aliases.find(({ hostname }) => hostname === 'landing.groupher.localhost')?.port,
    3002,
  )
  assert.equal(aliases.find(({ hostname }) => hostname === 'ws.groupher.localhost')?.port, 3005)
  assert.equal(
    aliases.find(({ hostname }) => hostname === 'workspace.groupher.localhost')?.port,
    3005,
  )
  assert.equal(
    aliases.some(({ hostname }) => hostname === 'dash.groupher.localhost'),
    false,
  )
  assert.equal(aliases.find(({ hostname }) => hostname === 'assets.groupher.localhost')?.port, 8002)
  assert.equal(
    aliases.find(({ hostname }) => hostname === 'assets-worker.groupher.localhost')?.port,
    8787,
  )
  assert.equal(
    aliases.some(({ hostname }) => hostname === 'dashboard.groupher.localhost'),
    false,
  )
})

test('cold start ensures HTTPS without recurring system setup, --force or startup services', async () => {
  const { manager, calls } = fixture()
  await manager.ensure()
  assert.deepEqual(calls[0], [
    'proxy',
    'start',
    '--https',
    '--port',
    '443',
    '--tld',
    'localhost',
    ...(process.platform === 'darwin' ? ['--unprivileged'] : []),
  ])
  assert.ok(
    calls.some((args) => args.join(' ') === 'alias ws.groupher.localhost 3005 --tld localhost'),
  )
  assert.ok(calls.every((args) => !args.includes('--force') && args[0] !== 'service'))
  assert.ok(calls.every(([command]) => command !== 'trust' && command !== 'hosts'))
})

test('concurrent ensures share preparation; later calls recover a proxy that exited', async () => {
  const { manager, calls, stopProxy } = fixture({ running: true })
  await Promise.all([manager.ensure(), manager.ensure(), manager.ensure()])
  assert.equal(calls.filter(([command]) => command === 'doctor').length, 1)
  assert.equal(calls.filter(([command]) => command === 'proxy').length, 0)
  stopProxy()
  await manager.ensure()
  assert.equal(calls.filter(([command]) => command === 'proxy').length, 1)
})

test('an alias owned by another process is rejected without replacing or stopping it', async () => {
  const { manager, calls } = fixture({ running: true, owned: true })
  await assert.rejects(manager.ensure(), /owned by PID 123/)
  assert.equal(
    calls.some(([command]) => command === 'alias'),
    false,
  )
})

test('removes only aliases still matching the reserved ports', async () => {
  const { manager, calls } = fixture({ running: true })
  await manager.ensure()
  await manager.removeOwnedAliases()
  assert.ok(
    calls.some((args) => args.join(' ') === 'alias --remove ws.groupher.localhost --tld localhost'),
  )
  const changed = fixture({ running: true, owned: true })
  await assert.rejects(changed.manager.removeOwnedAliases(), /changed ownership/)
  assert.ok(changed.calls.every((args) => args[0] !== 'alias'))
})

test('ordinary startup reports missing CA trust without attempting sudo setup', async () => {
  const { manager, calls } = fixture({ running: true, untrusted: true })
  await assert.rejects(manager.ensure(), /local CA is not trusted/)
  assert.ok(calls.every(([command]) => command !== 'trust' && command !== 'hosts'))
})

test('explicit setup owns idempotent CA trust and hosts initialization', async () => {
  const { manager, calls } = fixture({ running: true })
  await manager.ensure(true)
  assert.ok(calls.some(([command]) => command === 'trust'))
  assert.deepEqual(calls.at(-1), ['hosts', 'sync'])
})

test('failed elevation blocks startup and can be retried without falling back to another port', async () => {
  const { manager, calls } = fixture({ startFails: true })
  await assert.rejects(manager.ensure(), /sudo requires a terminal/)
  await assert.rejects(manager.ensure(), /Do not change ports/)
  assert.equal(calls.length, 2)
})

test('successful CLI exit cannot conceal a proxy on the wrong port', async () => {
  const { manager, calls } = fixture({ badPort: true })
  await assert.rejects(manager.ensure(), /not responding on port 443/)
  assert.equal(
    calls.some(([command]) => command === 'alias'),
    false,
  )
})

test('a live proxy with the wrong certificate cannot pass preparation', async () => {
  const { manager, calls } = fixture({ running: true, badTLS: true })
  await assert.rejects(manager.ensure(), /certificate check failed/)
  assert.equal(
    calls.some(([command]) => command === 'alias'),
    false,
  )
})

test('an exited owner is reclaimed once while concurrent callers remain serialized', async () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-stale-'))
  try {
    const child = spawnSync(process.execPath, ['-e', ''])
    assert.equal(child.status, 0)
    const lock = path.join(directory, 'portless.lock')
    mkdirSync(lock)
    writeFileSync(
      path.join(lock, 'owner.json'),
      JSON.stringify({ pid: child.pid, token: 'abandoned' }),
    )
    let active = 0
    let completed = 0
    await Promise.all(
      Array.from({ length: 8 }, () =>
        withPortlessLock(directory, async () => {
          assert.equal(active++, 0)
          await new Promise((resolve) => setTimeout(resolve, 5))
          assert.equal(active--, 1)
          completed++
        }),
      ),
    )
    assert.equal(completed, 8)
    assert.equal(existsSync(lock), false)
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})

test('a process killed inside the lock does not prevent the next setup', async () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-killed-'))
  try {
    const moduleUrl = new URL('./portless.ts', import.meta.url).href
    const script = [
      'import { withPortlessLock } from ' + JSON.stringify(moduleUrl),
      'await withPortlessLock(' +
        JSON.stringify(directory) +
        ', async () => { process.kill(process.pid, "SIGKILL") })',
    ].join(';')
    const child = spawnSync(process.execPath, ['--input-type=module', '-e', script], {
      timeout: 15000,
    })
    assert.equal(child.signal, 'SIGKILL', child.stderr?.toString())
    assert.equal(existsSync(path.join(directory, 'portless.lock', 'owner.json')), true)
    assert.equal(await withPortlessLock(directory, async () => 'recovered'), 'recovered')
    assert.equal(existsSync(path.join(directory, 'portless.lock')), false)
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})

test('unknown or truncated owner metadata is diagnosed without taking the lock', async () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-unknown-'))
  try {
    const lock = path.join(directory, 'portless.lock')
    mkdirSync(lock)
    for (const value of [undefined, '', '{', '{}']) {
      if (value !== undefined) writeFileSync(path.join(lock, 'owner.json'), value)
      assert.match((await reclaimPortlessLock(lock)) ?? '', /owner metadata is missing or invalid/)
      assert.equal(existsSync(lock), true)
    }
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})

test('wall-clock start labels never authorize reclaiming a live owner', async () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-wall-clock-'))
  try {
    const lock = path.join(directory, 'portless.lock')
    mkdirSync(lock)
    for (const recordedStart of ['Mon Jan  1 00:00:00 1900', 'linux:invalid']) {
      const owner = JSON.stringify({
        pid: process.pid,
        token: 'live-owner',
        processStart: recordedStart,
      })
      writeFileSync(path.join(lock, 'owner.json'), owner)
      assert.equal(await reclaimPortlessLock(lock), undefined)
      assert.equal(readFileSync(path.join(lock, 'owner.json'), 'utf8'), owner)
    }
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})

test(
  'Linux PID reuse is detected using boot identity and startup ticks',
  { skip: process.platform !== 'linux' },
  async () => {
    const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-reused-'))
    try {
      const lock = path.join(directory, 'portless.lock')
      mkdirSync(lock)
      const boot = readFileSync('/proc/sys/kernel/random/boot_id', 'utf8').trim()
      writeFileSync(
        path.join(lock, 'owner.json'),
        JSON.stringify({ pid: process.pid, token: 'old-owner', processStart: `linux:${boot}:0` }),
      )
      await reclaimPortlessLock(lock)
      assert.equal(existsSync(lock), false)
    } finally {
      rmSync(directory, { recursive: true, force: true })
    }
  },
)

test('Linux process identity uses startup ticks even when comm includes spaces and parentheses', () => {
  const boot = '12345678-1234-1234-1234-123456789abc'
  const fields = ['S', ...Array.from({ length: 18 }, () => '0'), '123456', '0']
  const stat = '42 (process (with spaces)) ' + fields.join(' ')
  assert.equal(linuxProcessIdentity(stat, boot), `linux:${boot}:123456`)
  assert.equal(linuxProcessIdentity(stat, boot + '\n'), `linux:${boot}:123456`)
  assert.equal(linuxProcessIdentity(stat, 'invalid'), undefined)
  assert.equal(linuxProcessIdentity('42 (short) S 0', boot), undefined)
})

test('an abandoned recovery claim is diagnosed rather than racing a replacement claim', async () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-recovery-'))
  try {
    const dead = spawnSync(process.execPath, ['-e', '']).pid
    const lock = path.join(directory, 'portless.lock')
    mkdirSync(lock)
    writeFileSync(path.join(lock, 'owner.json'), JSON.stringify({ pid: dead, token: 'dead-owner' }))
    writeFileSync(
      path.join(lock, 'recovering-dead-owner'),
      JSON.stringify({ pid: dead, token: 'dead-reclaimer' }),
    )
    assert.match((await reclaimPortlessLock(lock)) ?? '', /recovery claim is abandoned/)
    assert.equal(existsSync(lock), true)
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})

test('an owner change does not leave this reclaimer marker in the replacement lock', async () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-replaced-'))
  const originalKill = process.kill
  try {
    const dead = spawnSync(process.execPath, ['-e', '']).pid
    const lock = path.join(directory, 'portless.lock')
    mkdirSync(lock)
    const replacement = JSON.stringify({ pid: process.pid, token: 'new-owner' })
    writeFileSync(path.join(lock, 'owner.json'), JSON.stringify({ pid: dead, token: 'old-owner' }))
    process.kill = ((pid: number, signal: NodeJS.Signals | number = 0) => {
      if (pid === dead) writeFileSync(path.join(lock, 'owner.json'), replacement)
      return originalKill(pid, signal)
    }) as typeof process.kill
    await reclaimPortlessLock(lock)
    assert.equal(readFileSync(path.join(lock, 'owner.json'), 'utf8'), replacement)
    assert.equal(existsSync(path.join(lock, 'recovering-old-owner')), false)
  } finally {
    process.kill = originalKill
    rmSync(directory, { recursive: true, force: true })
  }
})

test('a live recovery claimant retains exclusive recovery ownership', async () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'groupher-portless-live-recovery-'))
  try {
    const dead = spawnSync(process.execPath, ['-e', '']).pid
    const lock = path.join(directory, 'portless.lock')
    mkdirSync(lock)
    writeFileSync(path.join(lock, 'owner.json'), JSON.stringify({ pid: dead, token: 'dead-owner' }))
    const claim = JSON.stringify({ pid: process.pid, token: 'live-reclaimer' })
    writeFileSync(path.join(lock, 'recovering-dead-owner'), claim)
    assert.equal(await reclaimPortlessLock(lock), undefined)
    assert.equal(readFileSync(path.join(lock, 'recovering-dead-owner'), 'utf8'), claim)
    assert.equal(existsSync(lock), true)
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})

test('alias initialization bounds concurrent CLI work and drains writers before releasing the Hub lock', async () => {
  const defs = Array.from({ length: 7 }, (_, index) => ({
    ...definitions[0],
    id: `sample-${index}`,
    port: 5000 + index,
    portlessUrl: `https://sample-${index}.groupher.localhost/`,
    endpoints: [],
  }))
  let active = 0
  let maximum = 0
  let completed = 0
  const manager = new PortlessManager(
    defs,
    {
      probe: async () => true,
      readCA: async () => 'test-ca',
      run: async (args) => {
        if (args[0] === 'doctor')
          return JSON.stringify({
            stateDir: '/test',
            proxyTarget: 'https://127.0.0.1',
            mode: 'HTTPS, .localhost',
            findings: [],
          })
        if (args[0] === 'list') return JSON.stringify({ routes: [] })
        if (args[0] === 'alias') {
          active += 1
          maximum = Math.max(maximum, active)
          try {
            if (args[1].includes('sample-0')) throw new Error('controlled failure')
            await new Promise((resolve) => setTimeout(resolve, 10))
          } finally {
            active -= 1
            completed += 1
          }
        }
        return ''
      },
    },
    lockDirectory,
  )
  await assert.rejects(manager.ensure(), /controlled failure/)
  assert.equal(maximum, 3)
  assert.equal(completed, 4)
  assert.equal(active, 0)
  assert.equal(existsSync(path.join(lockDirectory, 'portless.lock')), false)
})

test('alias cleanup bounds four writers and drains a failed batch before unlocking', async () => {
  const defs = Array.from({ length: 7 }, (_, index) => ({
    ...definitions[0],
    id: `cleanup-${index}`,
    port: 5100 + index,
    portlessUrl: `https://cleanup-${index}.groupher.localhost/`,
    endpoints: [],
  }))
  const routes = defs.map((definition) => ({
    hostname: new URL(definition.portlessUrl!).hostname,
    port: definition.port,
    pid: 0,
    url: definition.portlessUrl?.replace(/\/$/, ''),
  }))
  let active = 0
  let maximum = 0
  let completed = 0
  const manager = new PortlessManager(
    defs,
    {
      probe: async () => true,
      readCA: async () => 'test-ca',
      run: async (args) => {
        if (args[0] === 'list') return JSON.stringify({ routes })
        active += 1
        maximum = Math.max(maximum, active)
        try {
          await new Promise((resolve) => setTimeout(resolve, 10))
          if (args[2].includes('cleanup-0')) throw new Error('controlled removal failure')
        } finally {
          active -= 1
          completed += 1
        }
        return ''
      },
    },
    lockDirectory,
  )
  await assert.rejects(manager.removeOwnedAliases(), /controlled removal failure/)
  assert.equal(maximum, 4)
  assert.equal(completed, 4)
  assert.equal(active, 0)
  assert.equal(existsSync(path.join(lockDirectory, 'portless.lock')), false)
})

test('alias DNS/TLS probe uses health without entering app SSR and preserves proxy identity and CA checks', async (context) => {
  let observed: RequestOptions | undefined
  context.mock.method(https, 'request', ((
    options: RequestOptions,
    callback: (response: IncomingMessage) => void,
  ) => {
    observed = options
    const request = new EventEmitter() as ClientRequest
    request.end = (() => {
      callback({
        headers: { 'x-portless': '1' },
        statusCode: 503,
        resume() {},
      } as unknown as IncomingMessage)
      return request
    }) as ClientRequest['end']
    return request
  }) as typeof https.request)
  assert.equal(await probePortlessAlias('127.0.0.1', 'test-ca'), true)
  assert.equal(observed?.path, '/health')
  assert.equal(observed?.method, 'HEAD')
  assert.equal(observed?.hostname, '127.0.0.1')
  assert.equal(observed?.servername, '127.0.0.1')
  assert.equal(observed?.ca, 'test-ca')
  assert.equal(observed?.rejectUnauthorized, true)
  assert.equal(observed?.timeout, 1_500)
})
