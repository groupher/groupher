import { readFile } from 'node:fs/promises'
import path from 'node:path'

import type { BusinessOperation, BusinessOperationVariables } from '@groupher/api-sdk'

import { LocalFixtureError } from '../local-test-error.ts'
import { REPO_ROOT } from '../services.ts'
import { createSeedGraphqlSdk } from './business.ts'

const bookkeeping: Record<string, string> = {
  'sdk.prepare': 'prepare_seed_operation',
  'article.prepare': 'prepare_seed_article',
  'article.begin': 'begin_seed_article',
  'article.record': 'record_seed_article',
  'comment.prepare': 'prepare_seed_comment',
  'comment.record': 'record_seed_comment',
}

type Input = Record<string, unknown>
type Credential = { token: string } | { localSecret: string }

/** Run one repository-owned document against the Phoenix instance selected by the Hub. */
export async function sdkRequest(
  phoenix: URL,
  document: string,
  variables: Input,
  credential: Credential,
  fetcher = fetch,
) {
  if (phoenix.protocol !== 'http:' || phoenix.hostname !== '127.0.0.1' || !phoenix.port)
    throw new Error('Invalid managed Phoenix address.')
  const local = 'localSecret' in credential
  if (local !== document.startsWith('dev/'))
    throw new Error('Incorrect SDK credential for operation.')
  const query = await readFile(
    path.join(
      REPO_ROOT,
      local ? 'backend/api/sdk/dev/gql' : 'backend/api/sdk/gql',
      local ? document.slice('dev/'.length) + '.gql' : document + '.gql',
    ),
    'utf8',
  )
  const url = new URL(local ? '/seed/graphql' : '/graphql', phoenix)
  const headers: Record<string, string> = { 'Content-Type': 'application/json' }
  if (local) headers['X-Groupher-Local-Test'] = credential.localSecret
  else headers.Authorization = 'Bearer ' + credential.token
  const response = await fetcher(url, {
    method: 'POST',
    headers,
    redirect: 'error',
    signal: AbortSignal.timeout(120_000),
    body: JSON.stringify({ query, variables }),
  })
  if (!response.ok) throw new Error(`Phoenix rejected ${document} (HTTP ${response.status}).`)
  const payload = await response.json()
  const error = payload.errors?.[0]
  if (error) {
    if (local)
      throw new LocalFixtureError(error.extensions?.code || error.message, error.extensions)
    const message =
      typeof error.message === 'string' ? error.message : JSON.stringify(error.message)
    throw new Error(
      `${document}: ${message}${error.extensions?.code ? ' (' + error.extensions.code + ')' : ''}`,
    )
  }
  if (!payload.data || Object.keys(payload.data).length !== 1)
    throw new Error('Missing GraphQL operation result.')
  return Object.values(payload.data)[0] as any
}

export async function verifySeedUser(phoenix: URL, token: string, login: string, fetcher = fetch) {
  const viewer = await createSeedGraphqlSdk(phoenix, fetcher).viewer({ token })
  if (viewer?.isValid !== true || viewer.user?.login !== login)
    throw new Error('The Bearer token does not identify the selected test user.')
}

export function localSeedRequest(phoenix: URL, secret: string, run: string, body: Input) {
  const request = (document: string, variables: Input) =>
    sdkRequest(phoenix, 'dev/' + document, variables, { localSecret: secret })
  const { command, ...input } = body
  const name = String(command)
  if (bookkeeping[name]) return request(bookkeeping[name], { run, input: JSON.stringify(input) })
  switch (name) {
    case 'sdk.result':
      return request('seed_operation_result', {
        run,
        alias: input.alias,
        commandId: input.commandId,
      })
    case 'user.create':
      return request('create_seed_user', { run, alias: input.alias })
    case 'user.login':
      return request('login_seed_user', { run, alias: input.alias, community: input.community })
    case 'user.list':
      return request('list_seed_users', { run })
    case 'case.monitor-v3':
      return request('prepare_seed_monitor', {run, alias: input.alias, community: input.community})
    case 'home.observe':
      return request('observe_seed_home', {})
    case 'home.prepare':
      return request('prepare_seed_home', {})
    case 'user.grant':
      if (input.role === 'lord' && input.community && !input.scope && !input.permissions && !input.by && !input.pending)
        return request('grant_seed_community_lord', { run, alias: input.alias, community: input.community })
      if (input.role) throw new Error('Lord bootstrap cannot mix grant scopes or permissions.')
      if (input.scope !== 'global')
        throw new Error('Use seed admin commands for community memberships.')
      return request('grant_seed_global_permissions', {
        run,
        alias: input.alias,
        permissions: Object.keys(input.permissions as object),
      })
    case 'cleanup.run':
      return input.apply
        ? request('apply_seed_cleanup', {
            run,
            retainUnconfirmed: input['retain-unconfirmed'],
            reason: input.reason,
          })
        : request('preview_seed_cleanup', { run })
    default:
      throw new Error(`Unknown development SDK operation: ${name}`)
  }
}

export async function runBusinessOperation(
  command: BusinessOperation,
  input: Input,
  token: string,
  phoenix: URL,
  local: (input: Input) => Promise<any>,
  fetcher = fetch,
) {
  const alias = input.owner ?? input.by ?? input.as
  const sdk = createSeedGraphqlSdk(phoenix, fetcher)
  const session = await sdk.viewer({ token })
  if (session?.isValid !== true || !session.user?.login)
    throw new Error('A valid user Bearer is required.')
  const { variables, existing } = await local({
    ...input,
    command: 'sdk.prepare',
    operation: command,
    alias,
    login: session.user.login,
  })
  if (existing) return existing
  await sdk.executeBusinessOperation(
    command,
    variables as BusinessOperationVariables[BusinessOperation],
    { token },
  )
  return local({ command: 'sdk.result', alias, commandId: variables.commandId })
}
