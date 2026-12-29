import { ApiSdkError } from './errors.ts'
import { requiredBearer, type Credential, type GraphQLTransport } from './graphql.ts'

export type ContentSource =
  | { format: 'plate'; value: unknown[] }
  | { format: 'markdown'; markdown: string }

export type PublisherArticleThread = 'post' | 'blog' | 'changelog'

export type ArticlePublishPayload = {
  content: ContentSource
  title?: string
  digest?: string
  slug?: string
  tagIds?: string[]
  copyRight?: string
  linkAddr?: string
  subtitle?: string
  templateKey?: string
  coverUrl?: string
  coverUrlDark?: string
}

export type CommentPublishPayload = {
  content: ContentSource
}

export type ArticlePublishCommand = {
  commandId: string
  target: { community: string; thread: PublisherArticleThread }
  payload: ArticlePublishPayload
}

export type ArticleCreateCommand = ArticlePublishCommand & {
  action: 'article.create'
}

export type ArticleCreateAndPublishCommand = ArticlePublishCommand & {
  action: 'article.create_and_publish'
  payload: ArticlePublishPayload & { title: string }
}

export type CommentPublishCommand = {
  action: 'comment.create'
  commandId: string
  target: {
    article: { community: string; thread: string; innerId: string | number }
    parentId?: string | number
  }
  payload: CommentPublishPayload
}

export type PublisherCommand =
  | ArticleCreateCommand
  | ArticleCreateAndPublishCommand
  | CommentPublishCommand

export type PublisherRequestOptions = {
  endpoint: URL
  command: PublisherCommand
  credential: Credential
  transport: GraphQLTransport
  timeoutMs: number
}

const actions = new Set(['article.create', 'article.create_and_publish', 'comment.create'])

/**
 * Sends one formal Publisher command through the host-provided endpoint and transport.
 * The HTTP status and envelope stay available so callers keep their business error mapping.
 */
export async function executePublisherRequest(options: PublisherRequestOptions): Promise<Response> {
  const authorization = requiredBearer(options.credential)
  if (!actions.has(options.command.action))
    throw new ApiSdkError(`Unsupported Publisher action: ${options.command.action}.`, {
      code: 'unsupported_publisher_action',
    })

  return options.transport(options.endpoint, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: authorization,
    },
    redirect: 'error',
    signal: AbortSignal.timeout(options.timeoutMs),
    body: JSON.stringify(options.command),
  })
}
