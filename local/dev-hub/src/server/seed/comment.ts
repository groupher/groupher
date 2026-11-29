import { executePublishedSeedCommand } from './published-command.ts'
import { publish } from './publisher.ts'

type TPrepared = {
  ownerLogin: string
  command: {
    action: 'comment.create'
    commandId: string
    target: { article: { community: string; thread: string; innerId: string }; parentId?: string }
    payload: { content: { format: 'markdown'; markdown: string } }
  }
}

/** Resolve Publisher output into the comment reference owned by the fixture. */
export async function createLocalComment(
  prepared: TPrepared,
  token: string,
  phoenix: URL,
  publicRoot: string,
  record: (result: { commandId: string; commentInnerId: string }) => Promise<unknown>,
  viewerFetch = fetch,
  publishCommand = publish,
) {
  return executePublishedSeedCommand({
    resource: 'Comment',
    prepared,
    token,
    phoenix,
    publicRoot,
    viewerFetch,
    publishCommand,
    resolveReferences: (result) => {
      const commandId = result?.commandId
      const commentInnerId = String(result?.comment?.innerId || '')
      if (commandId !== prepared.command.commandId || !/^[1-9]\d*$/.test(commentInnerId))
        throw new Error('Comment Publisher returned invalid references.')
      return { commandId, commentInnerId }
    },
    record,
  })
}
