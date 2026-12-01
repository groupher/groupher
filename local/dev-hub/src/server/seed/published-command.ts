import { verifySeedUser } from './graphql.ts'
import { publish } from './publisher.ts'

type TExecuteOptions<
  TPrepared extends { ownerLogin: string; command: object },
  TReferences,
  TResult,
> = {
  resource: 'Article' | 'Comment'
  prepared: TPrepared
  token: string
  phoenix: URL
  publicRoot: string
  beforePublish?: () => Promise<void>
  resolveReferences: (result: any) => Promise<TReferences> | TReferences
  record: (references: TReferences) => Promise<TResult>
  viewerFetch?: typeof fetch
  publishCommand?: typeof publish
}

/** Run the shared Bearer → Publisher → confirmed references → fixture record flow. */
export async function executePublishedSeedCommand<
  TPrepared extends { ownerLogin: string; command: object },
  TReferences,
  TResult,
>(options: TExecuteOptions<TPrepared, TReferences, TResult>): Promise<TResult> {
  const { resource, prepared, token, phoenix, publicRoot } = options
  if (
    !/^groupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost$/.test(publicRoot) ||
    phoenix.protocol !== 'http:' ||
    phoenix.hostname !== '127.0.0.1' ||
    !phoenix.port
  )
    throw new Error(`Invalid local ${resource.toLowerCase()} environment.`)

  await verifySeedUser(phoenix, token, prepared.ownerLogin, options.viewerFetch)
  await options.beforePublish?.()

  const response = await (options.publishCommand ?? publish)(publicRoot, token, prepared.command)
  let payload: any
  try {
    payload = await response.json()
  } catch {
    throw new Error(`${resource} Publisher returned an invalid response.`)
  }

  if (!response.ok || payload?.ok !== true) {
    const code = payload?.error?.code
    const detail = typeof code === 'string' && /^[a-z0-9_]+$/i.test(code) ? `, ${code}` : ''
    throw new Error(
      `${resource} Publisher rejected the request (HTTP ${response.status}${detail}).`,
    )
  }

  const references = await options.resolveReferences(payload.result)
  return options.record(references)
}
