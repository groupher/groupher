// Only the isolated Actions runner owns these listeners. Local runs use Dev Hub.
import { execFileSync, spawn } from 'node:child_process'
import { appendFileSync, mkdirSync } from 'node:fs'
import { resolve } from 'node:path'

import {
  prepareLocalEnvironment,
  resolveLocalEnvironment,
} from '../../../local/dev-hub/src/server/local-environment.ts'
import { ciSeedDatabase, scenarioPorts } from '../../../local/dev-hub/src/server/seed/ci.ts'
import { REPO_ROOT, SERVICE_DEFINITIONS } from '../../../local/dev-hub/src/server/services.ts'

async function main() {
  ciSeedDatabase()
  const id = process.argv[2] as keyof typeof scenarioPorts
  const definition = SERVICE_DEFINITIONS.find((service) => service.id === id)
  if (!definition) throw new Error(`Unknown service: ${id}`)
  const state = await prepareLocalEnvironment(REPO_ROOT)
  const { env } = resolveLocalEnvironment(id, state, definition)
  const auth = `http://auth.groupher.localhost:${scenarioPorts.auth}`
  const graphql = `http://127.0.0.1:${scenarioPorts.phoenix}/graphql`
  const commands: Record<keyof typeof scenarioPorts, [string, string[], string]> = {
    phoenix: ['mix', ['phx.server'], 'backend/api'],
    auth: ['pnpm', ['exec', 'tsx', 'src/server.ts'], 'backend/auth'],
    community: ['pnpm', ['run', 'dev:managed'], 'frontend/community'],
    workspace: ['pnpm', ['run', 'dev:managed'], 'frontend/workspace'],
  }
  const [command, args, cwd] = commands[id]
  const serviceEnv = {
    ...process.env,
    ...env,
    PORT: String(scenarioPorts[id]),
    DB_NAME: process.env.DB_NAME,
    DB_HOST: process.env.DB_HOST,
    DB_POOL_SIZE: process.env.DB_POOL_SIZE,
    E2E_AUTH_STACK: '1',
    ...(id === 'phoenix'
      ? {
          EVENT_HUB_LIVE_SCOPES: 'direct_mentions,post_subscriptions,search,interaction',
          EVENT_HUB_LIVE_TOPICS: 'true',
          SEARCH_ARTIMENTS_ENABLED: 'false',
          SEARCH_WRITER_GENERATION: '2',
          SEARCH_WRITER_ENVIRONMENT: 'isolated',
          ALGOLIA_APPLICATION_ID: 'isolated',
          ALGOLIA_INDEX_NAME: 'artiments',
        }
      : {}),
    ...(id === 'auth' && process.env.SCENARIO_INBOX === '1'
      ? {
          AUTH_TEST_ALLOWED_ORIGINS: `http://community.groupher.localhost:${scenarioPorts.community}`,
        }
      : {}),
    SCENARIO_SSR_TRACE: '1',
    AUTH_URL: auth,
    NEXT_PUBLIC_AUTH_ENDPOINT: `${auth}/api/auth`,
    SERVICE_AUTH_ISSUER: auth,
    SERVICE_AUTH_JWKS_URL: `http://127.0.0.1:${scenarioPorts.auth}/.well-known/jwks.json`,
    SERVICE_AUTH_TOKEN_ENDPOINT: `http://127.0.0.1:${scenarioPorts.auth}/oauth2/token`,
    PHOENIX_GRAPHQL_ENDPOINT: graphql,
    GRAPHQL_ENDPOINT: graphql,
  }
  const directory = resolve(REPO_ROOT, cwd)
  if (id === 'phoenix' && process.env.SCENARIO_INBOX === '1') {
    // 空库接管只在唯一producer发生；消费者核验恢复后的同代写权，禁止再次接管。
    execFileSync('mix', ['run', '--no-start', '../../scripts/ci/backend-browser-ownership.exs'], {
      cwd: directory,
      env: { ...serviceEnv, CI_BROWSER_OWNERSHIP_CHECK: 'owned' },
      stdio: 'inherit',
    })
  }
  const child = spawn(command, args, { cwd: directory, stdio: 'inherit', env: serviceEnv })
  const evidenceDirectory = resolve(REPO_ROOT, '.playwright/scenarios')
  mkdirSync(evidenceDirectory, { recursive: true })
  const record = (event: string, detail: Record<string, unknown> = {}) =>
    appendFileSync(
      resolve(evidenceDirectory, 'service-processes.jsonl'),
      JSON.stringify({
        event,
        service: id,
        pid: child.pid,
        port: scenarioPorts[id],
        run: process.env.GITHUB_RUN_ID,
        attempt: process.env.GITHUB_RUN_ATTEMPT,
        head: process.env.SCENARIO_HEAD,
        at: new Date().toISOString(),
        ...detail,
      }) + '\n',
    )
  record('service.start')
  let stopping = false
  for (const signal of ['SIGTERM', 'SIGINT'] as const)
    process.on(signal, () => {
      stopping = true
      record('service.stop-request', { signal })
      child.kill(signal)
    })
  child.once('error', (error) => {
    record('service.spawn-error', { error: error.name })
    process.exitCode = 1
  })
  child.once('exit', (code, signal) => {
    record('service.exit', { code, signal, requested: stopping })
    process.exitCode = stopping ? 0 : (code ?? 1)
  })
}

void main()
