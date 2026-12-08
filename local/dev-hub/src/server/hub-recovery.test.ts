import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'

import { runHubCommand } from './cli.ts'
import { downControlOnly, releaseExitingHub, upControlOnly } from './control-lifecycle.ts'
import {
  initializePrimary,
  markRunReady,
  readRegisteredRun,
  readRegisteredState,
  registerCheckout,
  reserveRun,
} from './environment-registry.ts'
import { HubUnavailableError, hubServicePorts, inspectHubRun } from './hub-health.ts'
import { isHubProcessAlive, processStartTime } from './hub-process.ts'
import { resolveHubRoute } from './hub-route.ts'
import { resolveCheckout } from './worktree-identity.ts'

async function waitUntil(check: () => boolean | Promise<boolean>) {
  const deadline = Date.now() + 5000
  while (!(await check())) {
    if (Date.now() >= deadline) throw new Error('Fixture did not settle')
    await delay(20)
  }
}

async function fixture() {
  const base = await realpath(await mkdtemp(path.join(tmpdir(), 'hub-recovery-')))
  const root = path.join(base, 'checkout')
  const registry = path.join(base, 'registry')
  execFileSync('git', ['init', '-q', root])
  const identity = await resolveCheckout(root)
  await initializePrimary(registry, identity)
  const probe = createServer()
  await new Promise<void>((resolve) => probe.listen(0, '127.0.0.1', resolve))
  const port = (probe.address() as { port: number }).port
  await new Promise<void>((resolve) => probe.close(() => resolve()))
  const script = path.join(base, 'child.mjs')
  await writeFile(
    script,
    `import { startControlOnly } from ${JSON.stringify(new URL('./control-only-server.ts', import.meta.url).href)};
const server = await startControlOnly(${JSON.stringify(root)}, ${JSON.stringify(registry)}, process.env.DEV_HUB_INSTANCE_ID, Number(process.env.DEV_HUB_PORT));
process.on('SIGTERM', () => server.close());`,
  )
  const options = {
    entryPath: script,
    cwd: process.cwd(),
    logDirectory: path.join(base, 'logs'),
    ports: [port],
    timeoutMs: 5000,
  }
  const deadPid = Number(
    execFileSync(process.execPath, ['-e', 'process.stdout.write(String(process.pid))'], {
      encoding: 'utf8',
    }),
  )
  const stale = async () => {
    const run = await reserveRun(registry, identity, { ports: [port] })
    return markRunReady(registry, identity, run.instanceId, deadPid, new Date(0).toISOString())
  }
  const health = async () => {
    const { environment, run } = await readRegisteredState(registry, identity)
    return inspectHubRun(identity, environment, run!)
  }
  const cleanup = async () => {
    const run = await readRegisteredRun(registry, identity)
    if (run?.pid && isHubProcessAlive(run.pid) && run.pid !== process.pid) {
      process.kill(run.pid, 'SIGTERM')
      await waitUntil(() => !isHubProcessAlive(run.pid!))
    }
    await rm(base, { recursive: true, force: true })
  }
  return { base, root, registry, identity, port, options, stale, health, cleanup }
}

test('status identifies an exited Hub without mutating its registration', async () => {
  const f = await fixture()
  try {
    const old = await f.stale()
    const before = await readFile(path.join(f.registry, 'registry.json'), 'utf8')
    const health = await f.health()
    assert.equal(health.status, 'stopped')
    await assert.rejects(resolveHubRoute(f.root, f.registry), HubUnavailableError)
    const result = await runHubCommand(['status'], fetch, undefined, async () => {
      throw new HubUnavailableError(health)
    })
    assert.deepEqual(result, { hub: health })
    assert.equal(await readFile(path.join(f.registry, 'registry.json'), 'utf8'), before)
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, old.instanceId)
  } finally {
    await f.cleanup()
  }
})

test('up recovers a dead registration and starts exactly one replacement', async () => {
  const f = await fixture()
  try {
    const old = await f.stale()
    const results = await Promise.allSettled([
      upControlOnly(f.identity, f.registry, f.options),
      upControlOnly(f.identity, f.registry, f.options),
    ])
    const started = results.filter((r) => r.status === 'fulfilled').map((r) => r.value.instanceId)
    assert.ok(started.length)
    assert.equal(new Set(started).size, 1)
    assert.notEqual(started[0], old.instanceId)
    assert.equal((await f.health()).status, 'running')
    await downControlOnly(f.identity, f.registry)
    assert.equal(await readRegisteredRun(f.registry, f.identity), null)
  } finally {
    await f.cleanup()
  }
})

test('normal SIGTERM exit removes its own registration', async () => {
  const f = await fixture()
  try {
    await upControlOnly(f.identity, f.registry, f.options)
    const run = (await readRegisteredRun(f.registry, f.identity))!
    process.kill(run.pid!, 'SIGTERM')
    await waitUntil(async () => (await readRegisteredRun(f.registry, f.identity)) === null)
    await waitUntil(() => !isHubProcessAlive(run.pid!))
  } finally {
    await f.cleanup()
  }
})

test('a reused PID is a conflict and cannot be recovered or signalled', async () => {
  const f = await fixture()
  try {
    const run = await reserveRun(f.registry, f.identity, { ports: [f.port] })
    await markRunReady(
      f.registry,
      f.identity,
      run.instanceId,
      process.pid,
      new Date(0).toISOString(),
    )
    assert.equal((await f.health()).status, 'conflict')
    await assert.rejects(upControlOnly(f.identity, f.registry, f.options), /PID/)
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, run.instanceId)
  } finally {
    await f.cleanup()
  }
})

test('a live process without a responding API stays registered', async () => {
  const f = await fixture()
  try {
    const run = await reserveRun(f.registry, f.identity, { ports: [f.port] })
    await markRunReady(
      f.registry,
      f.identity,
      run.instanceId,
      process.pid,
      await processStartTime(process.pid),
    )
    assert.equal((await f.health()).status, 'unresponsive')
    await assert.rejects(upControlOnly(f.identity, f.registry, f.options), /无响应/)
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, run.instanceId)
  } finally {
    await f.cleanup()
  }
})

test('a foreign API at the recorded port is an identity conflict', async () => {
  const f = await fixture()
  const server = createServer((_request, response) => {
    response.setHeader('content-type', 'application/json')
    response.end(JSON.stringify({ repoRoot: 'another-checkout' }))
  })
  try {
    const run = await reserveRun(f.registry, f.identity, { ports: [f.port] })
    await markRunReady(
      f.registry,
      f.identity,
      run.instanceId,
      process.pid,
      await processStartTime(process.pid),
    )
    await new Promise<void>((resolve) => server.listen(f.port, '127.0.0.1', resolve))
    assert.equal((await f.health()).status, 'conflict')
    await assert.rejects(upControlOnly(f.identity, f.registry, f.options), /身份/)
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, run.instanceId)
  } finally {
    if (server.listening) await new Promise<void>((resolve) => server.close(() => resolve()))
    await f.cleanup()
  }
})

test('a residual product service blocks recovery and reports its port', async () => {
  const f = await fixture()
  const server = createServer()
  try {
    const secondaryRoot = path.join(f.base, 'secondary')
    execFileSync('git', ['init', '-q', secondaryRoot])
    const secondary = await resolveCheckout(secondaryRoot)
    await registerCheckout(f.registry, secondary)
    const run = await reserveRun(f.registry, secondary, {
      ports: [f.port],
      mode: 'full',
      serviceIds: ['phoenix'],
    })
    const dead = Number(
      execFileSync(process.execPath, ['-e', 'process.stdout.write(String(process.pid))'], {
        encoding: 'utf8',
      }),
    )
    await markRunReady(f.registry, secondary, run.instanceId, dead, new Date(0).toISOString())
    await new Promise<void>((resolve) =>
      server.listen(run.servicePorts!.phoenix, '127.0.0.1', resolve),
    )
    const { environment } = await readRegisteredState(f.registry, secondary)
    const health = await inspectHubRun(
      secondary,
      environment,
      (await readRegisteredRun(f.registry, secondary))!,
    )
    assert.equal(health.status, 'orphaned')
    assert.deepEqual(health.listeners, [{ service: 'phoenix', port: run.servicePorts!.phoenix }])
    await assert.rejects(
      upControlOnly(secondary, f.registry, { ...f.options, mode: 'full', serviceIds: ['phoenix'] }),
      /phoenix:/,
    )
    assert.equal((await readRegisteredRun(f.registry, secondary))?.instanceId, run.instanceId)
    assert.equal(server.listening, true)
  } finally {
    if (server.listening) await new Promise<void>((resolve) => server.close(() => resolve()))
    await f.cleanup()
  }
})

test('SIGKILL leaves a stale record that the next up safely replaces', async () => {
  const f = await fixture()
  try {
    await upControlOnly(f.identity, f.registry, f.options)
    const old = (await readRegisteredRun(f.registry, f.identity))!
    process.kill(old.pid!, 'SIGKILL')
    await waitUntil(() => !isHubProcessAlive(old.pid!))
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, old.instanceId)
    const replacement = await upControlOnly(f.identity, f.registry, f.options)
    assert.notEqual(replacement.instanceId, old.instanceId)
    assert.equal((await f.health()).status, 'running')
  } finally {
    await f.cleanup()
  }
})

test('an unexpired startup is reported without launching another child', async () => {
  const f = await fixture()
  try {
    const run = await reserveRun(f.registry, f.identity, { ports: [f.port] })
    assert.equal((await f.health()).status, 'starting')
    await assert.rejects(upControlOnly(f.identity, f.registry, f.options), /already registered/)
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, run.instanceId)
  } finally {
    await f.cleanup()
  }
})

test('an expired startup whose owner exited can be recovered', async () => {
  const f = await fixture()
  try {
    const run = await reserveRun(f.registry, f.identity, { ports: [f.port] })
    const file = path.join(f.registry, 'registry.json')
    const data = JSON.parse(await readFile(file, 'utf8'))
    data.runs[f.identity.worktreeId].deadline = new Date(0).toISOString()
    data.runs[f.identity.worktreeId].starterPid = Number(
      execFileSync(process.execPath, ['-e', 'process.stdout.write(String(process.pid))'], {
        encoding: 'utf8',
      }),
    )
    await writeFile(file, JSON.stringify(data))
    assert.equal((await f.health()).status, 'stopped')
    const replacement = await upControlOnly(f.identity, f.registry, f.options)
    assert.notEqual(replacement.instanceId, run.instanceId)
  } finally {
    await f.cleanup()
  }
})

test('failed owned-alias cleanup retains the old registration', async () => {
  const f = await fixture()
  try {
    const old = await f.stale()
    await assert.rejects(
      upControlOnly(f.identity, f.registry, {
        ...f.options,
        cleanupAliases: async () => {
          throw new Error('fixture alias cleanup failed')
        },
      }),
      /fixture alias cleanup failed/,
    )
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, old.instanceId)
  } finally {
    await f.cleanup()
  }
})

test('a listener left on the Hub port is not stopped or replaced', async () => {
  const f = await fixture()
  const server = createServer()
  try {
    const old = await f.stale()
    await new Promise<void>((resolve) => server.listen(f.port, '127.0.0.1', resolve))
    const health = await f.health()
    assert.equal(health.status, 'orphaned')
    assert.deepEqual(health.listeners, [{ service: 'hub', port: f.port }])
    await assert.rejects(upControlOnly(f.identity, f.registry, f.options), /hub:/)
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, old.instanceId)
    assert.equal(server.listening, true)
  } finally {
    if (server.listening) await new Promise<void>((resolve) => server.close(() => resolve()))
    await f.cleanup()
  }
})

test('a stale exiting instance cannot clear a newer registration', async () => {
  const f = await fixture()
  try {
    const run = await reserveRun(f.registry, f.identity, { ports: [f.port] })
    await markRunReady(
      f.registry,
      f.identity,
      run.instanceId,
      process.pid,
      await processStartTime(process.pid),
    )
    await assert.rejects(
      releaseExitingHub(f.identity, f.registry, 'stale-instance'),
      /no longer owns/,
    )
    assert.equal((await readRegisteredRun(f.registry, f.identity))?.instanceId, run.instanceId)
  } finally {
    await f.cleanup()
  }
})

test('primary full-mode health includes fixed product ports without a reserved port map', async () => {
  const f = await fixture()
  try {
    const run = await f.stale()
    const { environment } = await readRegisteredState(f.registry, f.identity)
    assert.ok(Object.keys(hubServicePorts(environment, { ...run, mode: 'full' })).length > 0)
    assert.deepEqual(hubServicePorts(environment, run), {})
  } finally {
    await f.cleanup()
  }
})
