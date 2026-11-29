import { LocalFixtureError } from '../local-test-error.ts'
import { sdkRequest } from './graphql.ts'
import { executePublishedSeedCommand } from './published-command.ts'
import { publish } from './publisher.ts'

type TArticleReferences = { articleId: string; workingCopyId?: string; snapshotId?: string }
type TPrepared = {
  ownerLogin: string
  publish: boolean
  command: {
    action: 'article.create' | 'article.create_and_publish'
    commandId: string
    target: { community: string; thread: 'post' }
    payload: {
      title: string
      content: { format: 'markdown'; markdown: string }
      tagIds: string[]
    }
  }
}

/** Retry a lost local dispatch acknowledgement with the same attempt identity. */
export async function beginArticleDispatch(
  call: (input: Record<string, unknown>) => Promise<unknown>,
  input: Record<string, unknown>,
): Promise<void> {
  const begin = async () => {
    const result = await call(input)
    if (
      typeof input.commandId !== 'string' ||
      input.commandId.length === 0 ||
      typeof input.attemptId !== 'string' ||
      input.attemptId.length === 0 ||
      !result ||
      typeof result !== 'object' ||
      !('status' in result) ||
      result.status !== 'dispatched' ||
      !('commandId' in result) ||
      result.commandId !== input.commandId
    )
      throw new Error('Invalid Article dispatch acknowledgement.')
  }
  try {
    await begin()
  } catch (error) {
    if (error instanceof LocalFixtureError) throw error
    await begin()
  }
}

/** Resolve Publisher output into the article references owned by the fixture. */
export async function createLocalArticle(
  root: string,
  phoenix: URL,
  token: string,
  prepared: TPrepared,
  beginDispatch: () => Promise<void>,
  record: (refs: TArticleReferences) => Promise<void>,
  publishCommand = publish,
  viewerFetch = fetch,
) {
  return executePublishedSeedCommand({
    resource: 'Article',
    prepared,
    token,
    phoenix,
    publicRoot: root,
    beforePublish: beginDispatch,
    viewerFetch,
    publishCommand,
    resolveReferences: async (result) => {
      if (
        !result?.articleId ||
        (prepared.publish
          ? !result.snapshotId
          : !result.id || !Number.isSafeInteger(result.revision) || result.revision < 1)
      )
        throw new Error('Article Publisher returned invalid references.')

      let workingCopyId = result.id
      if (prepared.publish) {
        const copies = await sdkRequest(
          phoenix,
          'article/list_working_copies',
          {
            articleId: result.articleId,
            community: prepared.command.target.community,
          },
          { token },
          viewerFetch,
        )
        const defaults = copies.filter(
          (copy: { articleId: string; scopeType: string }) =>
            copy.articleId === result.articleId && copy.scopeType === 'default',
        )
        if (defaults.length !== 1 || !defaults[0].id)
          throw new Error('Missing canonical default WorkingCopy.')
        workingCopyId = defaults[0].id
      }

      return {
        articleId: result.articleId,
        workingCopyId,
        ...(prepared.publish ? { snapshotId: result.snapshotId } : {}),
      }
    },
    record,
  })
}
