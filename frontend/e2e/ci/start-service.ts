// Only the isolated Actions runner owns these listeners. Local runs use Dev Hub.
import { spawn } from 'node:child_process'
import { resolve } from 'node:path'

import {
  prepareLocalEnvironment,
  resolveLocalEnvironment,
} from '../../../local/dev-hub/src/server/local-environment.ts'
import { SERVICE_DEFINITIONS } from '../../../local/dev-hub/src/server/services.ts'

async function main() {
  if (process.env.GITHUB_ACTIONS !== 'true') throw new Error('Requires an isolated Actions job.')
  const id = process.argv[2]
  const definition = SERVICE_DEFINITIONS.find((service) => service.id === id)
  if (!definition) throw new Error(`Unknown service: ${id}`)
  const root = resolve(import.meta.dirname, '../../..')
  const state = await prepareLocalEnvironment(root)
  const { env } = resolveLocalEnvironment(id, state, definition)
  const auth = 'http://auth.groupher.localhost:3104'
  const graphql = 'http://127.0.0.1:4001/graphiql'
  const commands: Record<string, [string, string[], string, string]> = {
    phoenix: ['mix', ['phx.server'], 'backend/api', '4001'],
    auth: ['pnpm', ['exec', 'tsx', 'src/server.ts'], 'backend/auth', '3104'],
    community: ['pnpm', ['run', 'dev:managed'], 'frontend/community', '3107'],
    dash: ['pnpm', ['run', 'dev:managed'], 'frontend/dash', '3103'],
  }
  const [command, args, cwd, port] = commands[id]
  const child = spawn(command, args, {
    cwd: resolve(root, cwd),
    stdio: 'inherit',
    env: {
      ...process.env,
      ...env,
      PORT: port,
      DB_NAME: process.env.DB_NAME,
      DB_HOST: process.env.DB_HOST,
      DB_POOL_SIZE: process.env.DB_POOL_SIZE,
      E2E_AUTH_STACK: '1',
      AUTH_URL: auth,
      NEXT_PUBLIC_AUTH_ENDPOINT: `${auth}/api/auth`,
      SERVICE_AUTH_ISSUER: auth,
      SERVICE_AUTH_JWKS_URL: 'http://127.0.0.1:3104/.well-known/jwks.json',
      SERVICE_AUTH_TOKEN_ENDPOINT: 'http://127.0.0.1:3104/oauth2/token',
      PHOENIX_GRAPHQL_ENDPOINT: graphql,
      GRAPHQL_ENDPOINT: graphql,
    },
  })
  child.once('exit', (code) => {
    process.exitCode = code ?? 1
  })
}

void main()
