// Only the isolated Actions runner owns these listeners. Local runs use Dev Hub.
import { execFileSync, spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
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
    ...(id === 'phoenix' && process.env.SCENARIO_INBOX === '1'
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
    // The disposable, migrated Actions database has no producers or seeds yet.
    for (const action of ['bind', 'freeze', 'take-over']) {
      execFileSync('mix', ['search.ownership', action, '--offline', randomUUID()], {
        cwd: directory,
        env: { ...serviceEnv, SEARCH_WRITER_GENERATION: '1' },
        stdio: 'inherit',
      })
    }
  }
  const child = spawn(command, args, { cwd: directory, stdio: 'inherit', env: serviceEnv })
  child.once('exit', (code) => {
    process.exitCode = code ?? 1
  })
}

void main()
