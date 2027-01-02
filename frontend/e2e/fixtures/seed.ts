import { execFile, spawn } from 'node:child_process'
import { resolve } from 'node:path'
import { promisify } from 'node:util'

import type { MonitorAlias } from '../../../local/dev-hub/src/server/seed/cases/monitor'
import type { ThemeSession } from '../../../local/dev-hub/src/server/seed/cases/prepare'
import type { ThemeSeedRole } from '../../../local/dev-hub/src/server/seed/cases/roles'
import { measureSeed } from '../../../local/dev-hub/src/server/seed/observation'

export const repoRoot = resolve(__dirname, '../../..')

const exec = promisify(execFile)

export async function hub(...args: string[]): Promise<string> {
  const { stdout } = await exec('pnpm', ['--silent', 'devhub', ...args], { cwd: repoRoot })
  return stdout.trim()
}

export async function seed<T>(run: string, ...args: string[]): Promise<T> {
  return runSeed<T>(run, args)
}

/** Sends a seed write with the selected fixture identity. */
export async function seedAs<T>(run: string, token: string, ...args: string[]): Promise<T> {
  return runSeed<T>(run, args, token)
}

export async function monitorCase(run: string) {
  const response = await privateSeed(['local/dev-hub/src/server/seed/cases/monitor.ts', run])
  return monitorSessions(run, response)
}

async function privateSeed(command: string[]) {
  // 专用 fd 仅向当前 worker 交付会话。普通日志和子进程错误都不得进入报告。
  return new Promise<string>((resolve, reject) => {
    const fail = () => reject(new Error('Private seed preparation failed'))
    const child = spawn('bun', command, {
      cwd: repoRoot,
      stdio: ['ignore', 'ignore', 'ignore', 'pipe'],
    })
    const pipe = child.stdio[3]!
    const chunks: Buffer[] = []
    let size = 0
    child.once('error', fail)
    pipe.once('error', fail)
    pipe.on('data', (chunk: Buffer) => {
      size += chunk.length
      if (size > 64 * 1024) {
        child.kill()
        fail()
      } else chunks.push(chunk)
    })
    child.once('close', (code) => {
      if (code === 0) resolve(Buffer.concat(chunks).toString('utf8'))
      else fail()
    })
  })
}

export async function themeCase(run: string, roles: ThemeSeedRole[]) {
  const aliases = ['owner', ...roles]
  const response = await privateSeed([
    'local/dev-hub/src/server/cli.ts',
    'seed-theme-worker',
    run,
    aliases.join(','),
  ])
  return themeSessions(run, aliases, response)
}

export function themeSessions(run: string, aliases: string[], response: string) {
  const result = seedResponse<unknown>(run, response)
  const sessions = new Map<string, ThemeSession>()
  if (!Array.isArray(result) || result.length !== aliases.length)
    throw new Error('Invalid theme seed sessions')
  for (const entry of result) {
    if (!Array.isArray(entry) || entry.length !== 2) throw new Error('Invalid theme seed session')
    const [alias, session] = entry
    if (
      !aliases.includes(alias) ||
      sessions.has(alias) ||
      typeof session?.login !== 'string' ||
      !session.login ||
      typeof session.accessToken !== 'string' ||
      !session.accessToken ||
      /\s/.test(session.accessToken) ||
      typeof session.accessExpiresAt !== 'string' ||
      !Number.isFinite(Date.parse(session.accessExpiresAt)) ||
      [...sessions.values()].some(
        ({ accessToken, login }) => accessToken === session.accessToken || login === session.login,
      )
    )
      throw new Error('Invalid theme seed session')
    sessions.set(alias, session)
  }
  return sessions
}

export function monitorSessions(run: string, response: string) {
  const result = seedResponse<unknown>(run, response)
  const aliases: MonitorAlias[] = ['owner', 'only-mcp', 'no-access', 'platform-api-only']
  const sessions = new Map<MonitorAlias, string>()
  if (!Array.isArray(result) || result.length !== aliases.length)
    throw new Error('Invalid Monitor seed sessions')
  for (const entry of result) {
    if (!Array.isArray(entry) || entry.length !== 2) throw new Error('Invalid Monitor seed session')
    const [alias, token] = entry
    if (
      !aliases.includes(alias) ||
      sessions.has(alias) ||
      typeof token !== 'string' ||
      !token ||
      /\s/.test(token) ||
      [...sessions.values()].includes(token)
    )
      throw new Error('Invalid Monitor seed session')
    sessions.set(alias, token)
  }
  return sessions
}

function runSeed<T>(run: string, args: string[], token?: string): Promise<T> {
  return invokeSeed<T>(
    run,
    ['local/dev-hub/src/server/cli.ts', 'seed', ...args, '--run', run, '--json'],
    args.slice(0, 2).join(' '),
    token,
  )
}

async function invokeSeed<T>(
  run: string,
  command: string[],
  label: string,
  token?: string,
): Promise<T> {
  return measureSeed(run, `transport.${label}`, async () => {
    // Login stdout contains an access token. Never attach subprocess output to reports.
    // Use the same checkout-verified Dev Hub CLI as pnpm seed without nested pnpm processes per fixture.
    const { stdout } = await exec('bun', command, {
      cwd: repoRoot,
      ...(token ? { env: { ...process.env, GROUPHER_USER_TOKEN: token } } : {}),
    }).catch((error: { stderr?: string }) => {
      const code = error.stderr?.match(/"error"\s*:\s*"([a-z][a-z0-9_]{0,80})"/)?.[1]
      throw new Error(`Seed ${label} failed for ${run} (${code || 'command_failed'})`)
    })
    return seedResponse<T>(run, stdout)
  })
}

function seedResponse<T>(run: string, stdout: string): T {
  let envelope
  try {
    envelope = JSON.parse(stdout)
  } catch {
    throw new Error(`Invalid seed response for ${run}`)
  }
  if (
    envelope?.run !== run ||
    typeof envelope.environment !== 'string' ||
    resolve(envelope.environment) !== repoRoot
  )
    throw new Error(`Seed response came from another checkout or run (${run})`)
  return envelope.result as T
}
