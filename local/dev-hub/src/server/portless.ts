import { spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { lookup } from 'node:dns/promises'
import { link, mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import https from 'node:https'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { REPO_ROOT, SERVICE_DEFINITIONS, type TServiceDefinition } from './services.ts'
import { registryRoot } from './storage-paths.ts'

type TAlias = { hostname: string; port: number }
type TRoute = TAlias & { pid: number; url: string; upstream?: unknown }
type TPortlessControls = {
  run: (args: string[]) => Promise<string>
  probe: (ca?: string) => Promise<boolean>
  readCA: (stateDir: string) => Promise<string>
  probeAlias?: (hostname: string, ca: string) => Promise<boolean>
}

export class PortlessError extends Error {
  readonly statusCode = 409
}

type TLockOwner = { pid: number; token: string; processStart?: string }
/** 从 Linux 启动标识和进程启动 tick 构造不受校时影响的身份。 */
export function linuxProcessIdentity(stat: string, bootId: string): string | undefined {
  const boot = bootId.trim()
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(boot))
    return undefined
  const commEnd = stat.lastIndexOf(')')
  if (commEnd < 0) return undefined
  const fields = stat
    .slice(commEnd + 1)
    .trim()
    .split(/\s+/)
  // /proc/PID/stat field 3 is the first item after comm; field 22 is starttime.
  const ticks = fields[19]
  if (!ticks || !/^\d+$/.test(ticks)) return undefined
  return `linux:${boot}:${ticks}`
}

async function processStart(pid: number): Promise<string | undefined> {
  if (process.platform !== 'linux') return undefined
  try {
    const [stat, bootId] = await Promise.all([
      readFile(`/proc/${pid}/stat`, 'utf8'),
      readFile('/proc/sys/kernel/random/boot_id', 'utf8'),
    ])
    return linuxProcessIdentity(stat, bootId)
  } catch {
    return undefined
  }
}

function parseOwner(raw: string): TLockOwner | undefined {
  try {
    const owner = JSON.parse(raw)
    if (
      !Number.isSafeInteger(owner.pid) ||
      owner.pid <= 0 ||
      typeof owner.token !== 'string' ||
      !/^[a-zA-Z0-9_-]{1,128}$/.test(owner.token) ||
      (owner.processStart !== undefined &&
        (typeof owner.processStart !== 'string' || owner.processStart.length > 512))
    )
      return undefined
    return owner
  } catch {
    return undefined
  }
}

async function ownerGone(owner: TLockOwner): Promise<boolean> {
  try {
    process.kill(owner.pid, 0)
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === 'ESRCH'
  }
  // Wall-clock labels (including old ps lstart values) are not ownership proof.
  // Other platforms, unreadable /proc and unknown formats all remain fail-closed.
  if (
    process.platform !== 'linux' ||
    !owner.processStart ||
    !/^linux:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:(?:0|[1-9]\d*)$/i.test(
      owner.processStart,
    )
  )
    return false
  const current = await processStart(owner.pid)
  return current !== undefined && current !== owner.processStart
}

/** 仅回收能证明原进程已退出的锁；未知 owner 或 recovery claim 保持拒绝接管。 */
export async function reclaimPortlessLock(lock: string): Promise<string | undefined> {
  const original = await readFile(path.join(lock, 'owner.json'), 'utf8').catch(() => '')
  const owner = parseOwner(original)
  if (!owner)
    return 'Portless lock owner metadata is missing or invalid; inspect it before manual recovery.'
  if (!(await ownerGone(owner))) return undefined
  // An old-format recovery directory has no verifiable owner identity.
  if (
    await readFile(path.join(lock, 'recovering'), 'utf8').then(
      () => true,
      (error) => (error as NodeJS.ErrnoException).code !== 'ENOENT',
    )
  )
    return 'Portless recovery ownership is unknown; inspect the recovery marker before manual recovery.'

  const recovery = path.join(lock, 'recovering-' + owner.token)
  const candidate = recovery + '.candidate-' + randomUUID()
  const claim = JSON.stringify({
    pid: process.pid,
    token: randomUUID(),
    processStart: await processStart(process.pid),
  })
  try {
    await writeFile(candidate, claim, { flag: 'wx', mode: 0o600 })
    await link(candidate, recovery)
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code
    if (code === 'ENOENT') return undefined
    if (code !== 'EEXIST') throw error
    const existing = parseOwner(await readFile(recovery, 'utf8').catch(() => ''))
    if (!existing || (await ownerGone(existing)))
      return 'Portless recovery claim is abandoned or invalid; inspect it before manual recovery.'
    return undefined
  } finally {
    await rm(candidate, { force: true })
  }

  const retired = lock + '.retired-' + randomUUID()
  try {
    if ((await readFile(path.join(lock, 'owner.json'), 'utf8')) !== original) return undefined
    if (!(await ownerGone(owner))) return undefined
    await rename(lock, retired)
    await rm(retired, { recursive: true, force: true })
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error
  } finally {
    // The claim name belongs to this target's unique token, not a replacement owner.
    // Do not gate cleanup on the old owner.json, which may legitimately have changed.
    if ((await readFile(recovery, 'utf8').catch(() => '')) === claim)
      await rm(recovery, { force: true })
  }
  return undefined
}

/** Serialize shared Portless route changes across independently running Hubs. */
export async function withPortlessLock<T>(directory: string, action: () => Promise<T>): Promise<T> {
  await mkdir(directory, { recursive: true, mode: 0o700 })
  const lock = path.join(directory, 'portless.lock')
  const token = randomUUID()
  const deadline = performance.now() + 10_000
  const owner = JSON.stringify({
    pid: process.pid,
    token,
    processStart: await processStart(process.pid),
  })
  let recoveryDiagnostic: string | undefined
  while (true) {
    try {
      await mkdir(lock, { mode: 0o700 })
      break
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error
      recoveryDiagnostic = await reclaimPortlessLock(lock)
      if (performance.now() >= deadline)
        throw new Error(
          recoveryDiagnostic ?? 'Portless route lock is held; inspect its owner before recovery.',
        )
      await new Promise((resolve) => setTimeout(resolve, 25))
    }
  }
  try {
    await writeFile(path.join(lock, 'owner.json'), owner, {
      flag: 'wx',
      mode: 0o600,
    })
    return await action()
  } finally {
    const current = await readFile(path.join(lock, 'owner.json'), 'utf8').catch(() => '')
    if (current === owner) await rm(lock, { recursive: true, force: true })
  }
}

/** Generate static aliases from the same definitions used to start services. */
export function buildPortlessAliases(definitions: TServiceDefinition[]): TAlias[] {
  const aliases = new Map<string, number>()
  for (const definition of definitions) {
    for (const endpoint of [definition, ...(definition.endpoints ?? [])]) {
      if (!endpoint.portlessUrl || !endpoint.port) continue
      const url = new URL(endpoint.portlessUrl)
      if (url.protocol !== 'https:' || url.port || !url.hostname.endsWith('.localhost')) {
        throw new PortlessError(`Invalid canonical Portless URL: ${endpoint.portlessUrl}`)
      }
      const port = endpoint.port
      const existing = aliases.get(url.hostname)
      if (existing !== undefined && existing !== port) {
        throw new PortlessError(`Conflicting Portless ports for ${url.hostname}.`)
      }
      aliases.set(url.hostname, port)
    }
  }
  return Array.from(aliases, ([hostname, port]) => ({ hostname, port }))
}

/** Use the repository pin, never a global CLI or an on-demand package download. */
export function runPortless(args: string[]): Promise<string> {
  const cli = fileURLToPath(new URL('./cli.js', import.meta.resolve('portless')))
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [cli, ...args], {
      cwd: REPO_ROOT,
      env: {
        ...process.env,
        PORTLESS_PORT: '443',
        PORTLESS_HTTPS: '1',
        PORTLESS_TLD: 'localhost',
        PORTLESS_LAN: '0',
        // Only explicit setup may write hosts; routine startup stays unprivileged.
        ...(process.platform === 'darwin' ? { PORTLESS_SYNC_HOSTS: '0' } : {}),
      },
      stdio: [process.stdin.isTTY ? 'inherit' : 'ignore', 'pipe', 'pipe'],
      timeout: 30_000,
    })
    let output = ''
    let errors = ''
    child.stdout.on('data', (chunk: Buffer) => (output += chunk.toString()))
    child.stderr.on('data', (chunk: Buffer) => (errors += chunk.toString()))
    child.on('error', reject)
    child.on('close', (code) => {
      if (code === 0) resolve(output)
      else reject(new Error(`portless ${args.join(' ')} failed: ${errors || output || code}`))
    })
  })
}

/** Identify the daemon, then optionally verify TLS with its OS-trusted CA. */
export function probePortless(ca?: string): Promise<boolean> {
  return new Promise((resolve) => {
    const request = https.request(
      {
        hostname: '127.0.0.1',
        servername: 'groupher.localhost',
        port: 443,
        path: '/',
        method: 'HEAD',
        headers: { host: 'groupher.localhost' },
        rejectUnauthorized: ca !== undefined,
        ...(ca ? { ca } : {}),
        timeout: 1_500,
      },
      (response) => {
        response.resume()
        resolve(response.headers['x-portless'] === '1')
      },
    )
    request.on('error', () => resolve(false))
    request.on('timeout', () => request.destroy())
    request.end()
  })
}

/** Verify local name resolution and TLS for the actual sibling hostname. */
export async function probePortlessAlias(hostname: string, ca: string): Promise<boolean> {
  try {
    const addresses = await lookup(hostname, { all: true })
    if (
      addresses.length === 0 ||
      addresses.some(({ address }) => address !== '127.0.0.1' && address !== '::1')
    )
      return false
    return await new Promise((resolve) => {
      const request = https.request(
        {
          hostname: '127.0.0.1',
          servername: hostname,
          port: 443,
          path: '/health',
          method: 'HEAD',
          headers: { host: hostname },
          rejectUnauthorized: true,
          ca,
          timeout: 1_500,
        },
        (response) => {
          response.resume()
          resolve(response.headers['x-portless'] === '1')
        },
      )
      request.on('error', () => resolve(false))
      request.on('timeout', () => request.destroy())
      request.end()
    })
  } catch {
    return false
  }
}

/** Ensure on demand; never install a startup service or fall back to another port. */
export class PortlessManager {
  private pending: Promise<void> | null = null

  constructor(
    private readonly definitions = SERVICE_DEFINITIONS,
    private readonly controls: TPortlessControls = {
      run: runPortless,
      probe: probePortless,
      readCA: (stateDir) => readFile(path.join(stateDir, 'ca.pem'), 'utf8'),
    },
    private readonly lockDirectory = registryRoot(),
    private readonly verifyAliasHosts = false,
  ) {}

  ensure(initialize = false, syncHosts = false): Promise<void> {
    if (this.pending) return this.pending
    this.pending = this.ensureAliases(initialize, undefined, syncHosts).finally(() => {
      this.pending = null
    })
    return this.pending
  }

  ensureService(serviceId: string): Promise<void> {
    return this.definitions.some(
      (definition) => definition.id === serviceId && definition.verifyPortlessOnDemand,
    )
      ? this.ensureAliases(false, serviceId)
      : Promise.resolve()
  }

  private ensureAliases(initialize: boolean, serviceId?: string, syncHosts = false): Promise<void> {
    return withPortlessLock(this.lockDirectory, () =>
      this.prepare(initialize, serviceId, syncHosts),
    ).catch((error: unknown) => {
      const reason = error instanceof Error ? error.message : String(error)
      throw new PortlessError(
        `Portless is not ready: ${reason}\nRun pnpm portless:setup in a terminal if certificate trust or sudo is required. Do not change ports or disable HTTPS.`,
      )
    })
  }

  /** Remove only static aliases that still point to this instance's reserved ports. */
  async removeOwnedAliases(): Promise<void> {
    await withPortlessLock(this.lockDirectory, async () => {
      const aliases = buildPortlessAliases(this.definitions)
      const current = await this.routes()
      for (const alias of aliases) {
        const route = current.find((item) => item.hostname === alias.hostname)
        if (
          route &&
          (route.pid !== 0 ||
            route.port !== alias.port ||
            route.upstream !== undefined ||
            route.url !== `https://${alias.hostname}`)
        )
          throw new Error(`Refusing to remove an alias with changed ownership: ${alias.hostname}.`)
      }
      const owned = aliases.filter((alias) =>
        current.some((item) => item.hostname === alias.hostname),
      )
      for (let offset = 0; offset < owned.length; offset += 4) {
        const results = await Promise.allSettled(
          owned
            .slice(offset, offset + 4)
            .map((alias) =>
              this.controls.run(['alias', '--remove', alias.hostname, '--tld', 'localhost']),
            ),
        )
        const failed = results.find((result) => result.status === 'rejected')
        if (failed?.status === 'rejected') throw failed.reason
      }
      const remaining = await this.routes()
      if (aliases.some((alias) => remaining.some((item) => item.hostname === alias.hostname)))
        throw new Error('One or more owned Portless aliases could not be removed.')
    })
  }

  private async prepare(initialize: boolean, serviceId?: string, syncHosts = false): Promise<void> {
    const aliases = buildPortlessAliases(this.definitions)
    if (!(await this.controls.probe())) {
      await this.controls.run([
        'proxy',
        'start',
        '--https',
        '--port',
        '443',
        '--tld',
        'localhost',
        ...(process.platform === 'darwin' ? ['--unprivileged'] : []),
      ])
    }
    if (!(await this.controls.probe()))
      throw new Error('HTTPS proxy is not responding on port 443.')
    if (initialize) await this.controls.run(['trust'])
    const doctor = JSON.parse(await this.controls.run(['doctor', '--json'])) as {
      stateDir: string
      proxyTarget: string
      mode: string
      findings: Array<{ status: string; message: string; hint?: string }>
    }
    if (doctor.proxyTarget !== 'https://127.0.0.1' || doctor.mode !== 'HTTPS, .localhost') {
      throw new Error(`Unexpected proxy configuration: ${doctor.proxyTarget}, ${doctor.mode}.`)
    }
    if (doctor.findings.some(({ hint }) => hint === 'Run: portless trust')) {
      throw new Error('The local CA is not trusted. Run pnpm portless:setup once in a terminal.')
    }
    const ca = await this.controls.readCA(doctor.stateDir)
    if (!(await this.controls.probe(ca)))
      throw new Error('Portless HTTPS certificate check failed.')

    const current = await this.routes()
    // Refuse process-owned routes before changing any aliases. --force could
    // terminate another worktree's process, so it is deliberately never used.
    for (const alias of aliases) {
      const route = current.find((item) => item.hostname === alias.hostname)
      if (route && route.pid !== 0)
        throw new Error(`${alias.hostname} is owned by PID ${route.pid}.`)
    }
    const missing = aliases.filter((alias) => {
      const route = current.find((item) => item.hostname === alias.hostname)
      return !route || route.port !== alias.port || route.upstream !== undefined
    })
    // Portless 自身持有路由文件锁；限制 CLI 启动并发，失败时先等待本批
    // 全部写入者结束，再释放跨 Hub 锁。
    for (let offset = 0; offset < missing.length; offset += 4) {
      const results = await Promise.allSettled(
        missing
          .slice(offset, offset + 4)
          .map((alias) =>
            this.controls.run(['alias', alias.hostname, String(alias.port), '--tld', 'localhost']),
          ),
      )
      const failed = results.find((result) => result.status === 'rejected')
      if (failed?.status === 'rejected') throw failed.reason
    }
    const synced = await this.routes()
    for (const alias of aliases) {
      const route = synced.find((item) => item.hostname === alias.hostname)
      if (
        !route ||
        route.pid !== 0 ||
        route.port !== alias.port ||
        route.upstream !== undefined ||
        route.url !== `https://${alias.hostname}`
      ) {
        throw new Error(`Canonical alias verification failed for ${alias.hostname}.`)
      }
    }
    if (initialize || syncHosts) await this.controls.run(['hosts', 'sync'])
    if (this.verifyAliasHosts) {
      const probe = this.controls.probeAlias || probePortlessAlias
      const required = buildPortlessAliases(
        this.definitions.filter(
          (definition) => !definition.verifyPortlessOnDemand || definition.id === serviceId,
        ),
      )
      const results = await Promise.all(required.map((alias) => probe(alias.hostname, ca)))
      const badIndex = results.findIndex((valid) => !valid)
      if (badIndex >= 0)
        throw new Error(`Local DNS or TLS verification failed for ${required[badIndex].hostname}.`)
    }
  }

  private async routes(): Promise<TRoute[]> {
    return (JSON.parse(await this.controls.run(['list', '--json'])) as { routes: TRoute[] }).routes
  }
}
