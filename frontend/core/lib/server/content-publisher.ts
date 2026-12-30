import { AUTH_ERROR } from '@groupher/contracts/auth'
import {
  CONTENT_PUBLISH_ERROR_CODE,
  CONTENT_PUBLISH_ACTION,
  CONTENT_PUBLISH_RESOURCE,
  CONTENT_HISTORY_ORIGIN_SCOPE_BY_ACTION,
  CONTENT_SCOPE_BY_ACTION,
  parseContentPublishCommand,
  type TContentPublishCommand,
} from '@groupher/contracts/content-publish'
import { LOCAL_PHOENIX_GRAPHQL_ENDPOINT } from '@groupher/contracts/endpoint'
import {
  COMMAND_ACCOUNT_MISMATCH,
  GROUPHER_EXPECTED_ACCOUNT_HEADER,
  GROUPHER_USER_AUTHORIZATION_HEADER,
} from '@groupher/contracts/headers'
import { WIDGET_GRAPHQL_ROUTE } from '@groupher/contracts/widget'
import {
  CONTENT_PUBLISH_OPERATIONS,
  type TContentPublishOperation,
} from '@groupher/frontend-core/graphql/server-operations'
import { ArtimentPublisherError, publishContent } from '@groupher/publisher'
import { createServiceAuthClientFromEnv, type TServiceAuthClient } from '@groupher/service/auth'
import { print } from 'graphql'

const MAX_REQUEST_BYTES = 2 * 1024 * 1024
const RESPONSE_HEADERS = {
  'Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff',
}

type THandlerOptions = {
  backendToken: string
  environment?: Record<string, string | undefined>
  fetcher?: typeof fetch
  logger?: Pick<Console, 'info'>
  serviceAuthClient?: TServiceAuthClient
}

type TGraphQLPayload = {
  data?: Record<string, unknown>
  errors?: Array<{ extensions?: { code?: unknown }; message?: unknown }>
}

const graphQLErrorProjection = (errors: NonNullable<TGraphQLPayload['errors']>) => {
  const codes = new Set(errors.map(({ extensions }) => String(extensions?.code || '')))
  const authCode = [
    AUTH_ERROR.TOKEN_EXPIRED,
    AUTH_ERROR.TOKEN_INVALID,
    AUTH_ERROR.TOKEN_MISSING,
    AUTH_ERROR.SESSION_EXPIRED,
    AUTH_ERROR.SESSION_REVOKED,
  ].find((code) => codes.has(code))
  if (authCode) return { code: authCode, status: 401 }
  if (codes.has(COMMAND_ACCOUNT_MISMATCH)) return { code: COMMAND_ACCOUNT_MISMATCH, status: 409 }
  if (codes.has('SERVICE_SCOPE_FORBIDDEN')) return { code: 'forbidden', status: 403 }
  if (codes.has('RATE_LIMITED') || codes.has('429')) return { code: 'rate_limited', status: 429 }
  if (codes.has(String(CONTENT_PUBLISH_ERROR_CODE.COMMAND_ID_CONFLICT)))
    return { code: 'command_id_conflict', status: 422 }
  if (codes.has(String(CONTENT_PUBLISH_ERROR_CODE.COMMAND_RESULT_UNAVAILABLE)))
    return { code: 'command_result_unavailable', status: 422 }
  if (codes.has(String(CONTENT_PUBLISH_ERROR_CODE.COMMAND_RESULT_EXPIRED)))
    return { code: 'command_result_expired', status: 422 }
  // Receipt runner domain errors (registered in CMS.ErrorCat, not the generated
  // content-publish contract). These surface through the shared GraphQL
  // extensions.code channel, so the client can classify each command outcome.
  if (codes.has('4531')) return { code: 'command_resolution_pending', status: 422 }
  if (codes.has('4532')) return { code: 'command_id_required', status: 422 }
  if (codes.has('4535')) return { code: 'command_id_invalid', status: 422 }
  if (codes.has('4538')) return { code: 'invalid_command_intent', status: 422 }
  if (codes.has(String(CONTENT_PUBLISH_ERROR_CODE.DOCS_QUEUE_VERSION_CONFLICT)))
    return { code: 'docs_queue_version_conflict', status: 409 }
  if (codes.has(String(CONTENT_PUBLISH_ERROR_CODE.DOCS_QUEUE_COPY_REVISION_CONFLICT)))
    return { code: 'docs_queue_copy_revision_conflict', status: 409 }
  if (codes.has(String(CONTENT_PUBLISH_ERROR_CODE.ARTICLE_WORKING_COPY_REVISION_CONFLICT)))
    return { code: 'revision_conflict', status: 409 }
  if (codes.has(String(CONTENT_PUBLISH_ERROR_CODE.DOCS_STATE_CONFLICT)))
    return { code: 'revision_conflict', status: 409 }
  if (
    codes.has(String(CONTENT_PUBLISH_ERROR_CODE.DRAFT_VERSION_CONFLICT)) ||
    codes.has(String(CONTENT_PUBLISH_ERROR_CODE.COMMENT_BODY_VERSION_CONFLICT))
  )
    return { code: 'version_conflict', status: 409 }
  return { code: 'upstream_graphql_error', status: 422 }
}

type TAdapterOptions = Required<Pick<THandlerOptions, 'backendToken' | 'fetcher'>> & {
  environment: Record<string, string | undefined>
  expectedAccount?: string | null
  serviceAuthClient: TServiceAuthClient
}

let serviceAuthClient: TServiceAuthClient | undefined

const failure = (
  status: number,
  code: string,
  message: string,
  details?: unknown,
  headers?: HeadersInit,
): Response =>
  Response.json(
    { error: { code, message, ...(details === undefined ? {} : { details }) }, ok: false },
    { headers: { ...RESPONSE_HEADERS, ...headers }, status },
  )

const readJson = async (request: Request): Promise<unknown | Response> => {
  if (!request.headers.get('content-type')?.toLowerCase().startsWith('application/json')) {
    return failure(415, 'unsupported_media_type', 'Content-Type must be application/json.')
  }
  const declaredLength = Number(request.headers.get('content-length') || 0)
  if (declaredLength > MAX_REQUEST_BYTES) {
    return failure(413, 'payload_too_large', 'Content publish request is too large.')
  }
  const text = await request.text()
  if (new TextEncoder().encode(text).byteLength > MAX_REQUEST_BYTES) {
    return failure(413, 'payload_too_large', 'Content publish request is too large.')
  }
  try {
    return JSON.parse(text)
  } catch {
    return failure(400, 'invalid_json', 'Request body must contain valid JSON.')
  }
}

const phoenixEndpoint = (environment: Record<string, string | undefined>): string =>
  environment.GRAPHQL_ENDPOINT?.trim() ||
  environment.PHOENIX_GRAPHQL_ENDPOINT?.trim() ||
  LOCAL_PHOENIX_GRAPHQL_ENDPOINT

const executeMutation = async ({
  action,
  document,
  field,
  options,
  variables,
}: {
  action: TContentPublishCommand['action']
  document: TContentPublishOperation
  field: string
  options: TAdapterOptions
  variables: Record<string, unknown>
}): Promise<Response> => {
  const historyOriginScope = CONTENT_HISTORY_ORIGIN_SCOPE_BY_ACTION[action]
  const serviceToken = await options.serviceAuthClient.getToken({
    resource: CONTENT_PUBLISH_RESOURCE,
    scopes: historyOriginScope
      ? [CONTENT_SCOPE_BY_ACTION[action], historyOriginScope]
      : [CONTENT_SCOPE_BY_ACTION[action]],
  })
  const fetcher = options.fetcher
  const response = await fetcher(phoenixEndpoint(options.environment), {
    body: JSON.stringify({ query: print(document), variables }),
    cache: 'no-store',
    headers: {
      authorization: `Bearer ${serviceToken}`,
      'content-type': 'application/json',
      [GROUPHER_USER_AUTHORIZATION_HEADER]: `Bearer ${options.backendToken}`,
      ...(options.expectedAccount === null || options.expectedAccount === undefined
        ? {}
        : { [GROUPHER_EXPECTED_ACCOUNT_HEADER]: options.expectedAccount }),
    },
    method: 'POST',
  })
  const text = await response.text()
  let payload: TGraphQLPayload
  try {
    payload = JSON.parse(text) as TGraphQLPayload
  } catch {
    return failure(
      502,
      'upstream_invalid_response',
      'Content service returned an invalid response.',
    )
  }
  if (payload.errors?.length) {
    const { code, status } = graphQLErrorProjection(payload.errors)
    return failure(
      status,
      code,
      'Content service rejected the command.',
      undefined,
      status === 429 && response.headers.get('retry-after')
        ? { 'Retry-After': response.headers.get('retry-after') as string }
        : undefined,
    )
  }
  if (response.status === 429) {
    const retryAfter = response.headers.get('retry-after')
    return failure(
      429,
      'rate_limited',
      'Content service rejected the command.',
      undefined,
      retryAfter ? { 'Retry-After': retryAfter } : undefined,
    )
  }
  if (!response.ok || !payload.data?.[field]) {
    return failure(502, 'upstream_failure', 'Content service could not complete the command.')
  }
  return Response.json({ ok: true, result: payload.data[field] }, { headers: RESPONSE_HEADERS })
}

const graphqlBodyBag = <T extends { thumbnail: unknown }>(bodyBag: T) => ({
  ...bodyBag,
  thumbnail: JSON.stringify(bodyBag.thumbnail ?? null),
})

const createComment = async (
  command: Extract<
    TContentPublishCommand,
    { action: typeof CONTENT_PUBLISH_ACTION.CREATE_COMMENT }
  >,
  options: TAdapterOptions,
): Promise<Response> => {
  const bodyBag = await publishContent(command.payload.content)
  const reply = !!command.target.parentId
  return executeMutation({
    action: command.action,
    document: reply
      ? CONTENT_PUBLISH_OPERATIONS.replyComment
      : CONTENT_PUBLISH_OPERATIONS.createComment,
    field: reply ? 'replyComment' : 'createComment',
    options,
    variables: reply
      ? {
          bodyBag: graphqlBodyBag(bodyBag),
          commandId: command.commandId,
          comment: { article: command.target.article, innerId: command.target.parentId },
        }
      : {
          article: command.target.article,
          bodyBag: graphqlBodyBag(bodyBag),
          commandId: command.commandId,
        },
  })
}

const updateComment = async (
  command: Extract<
    TContentPublishCommand,
    { action: typeof CONTENT_PUBLISH_ACTION.UPDATE_COMMENT }
  >,
  options: TAdapterOptions,
): Promise<Response> => {
  const bodyBag = await publishContent(command.payload.content)
  return executeMutation({
    action: command.action,
    document: CONTENT_PUBLISH_OPERATIONS.updateComment,
    field: 'updateComment',
    options,
    variables: {
      bodyBag: graphqlBodyBag(bodyBag),
      commandId: command.commandId,
      comment: command.target.comment,
      ...(command.payload.itemEdits && { itemEdits: command.payload.itemEdits }),
      ...(command.payload.annotationNotes && { annotationNotes: command.payload.annotationNotes }),
      expectedVersion: command.expectedVersion,
    },
  })
}

const createArticle = async (
  command: Extract<
    TContentPublishCommand,
    { action: typeof CONTENT_PUBLISH_ACTION.CREATE_ARTICLE }
  >,
  options: TAdapterOptions,
): Promise<Response> => {
  const bodyBag = await publishContent(command.payload.content)
  return executeMutation({
    action: command.action,
    document: CONTENT_PUBLISH_OPERATIONS.createArticle,
    field: 'createArticle',
    options,
    variables: {
      bodyBag: graphqlBodyBag(bodyBag),
      commandId: command.commandId,
      community: command.target.community,
      copyRight: command.payload.copyRight,
      digest: command.payload.digest,
      coverUrl: command.payload.coverUrl,
      coverUrlDark: command.payload.coverUrlDark,
      linkAddr: command.payload.linkAddr,
      slug: command.payload.slug,
      subtitle: command.payload.subtitle,
      tagIds: command.payload.tagIds,
      templateKey: command.payload.templateKey,
      thread: command.target.thread.toUpperCase(),
      title: command.payload.title,
    },
  })
}

const createAndPublishArticle = async (
  command: Extract<
    TContentPublishCommand,
    { action: typeof CONTENT_PUBLISH_ACTION.CREATE_AND_PUBLISH_ARTICLE }
  >,
  options: TAdapterOptions,
): Promise<Response> => {
  const bodyBag = await publishContent(command.payload.content)
  return executeMutation({
    action: command.action,
    document: CONTENT_PUBLISH_OPERATIONS.createAndPublishArticle,
    field: 'createAndPublishArticle',
    options,
    variables: {
      bodyBag: graphqlBodyBag(bodyBag),
      commandId: command.commandId,
      community: command.target.community,
      copyRight: command.payload.copyRight,
      digest: command.payload.digest,
      coverUrl: command.payload.coverUrl,
      coverUrlDark: command.payload.coverUrlDark,
      linkAddr: command.payload.linkAddr,
      slug: command.payload.slug,
      subtitle: command.payload.subtitle,
      tagIds: command.payload.tagIds,
      templateKey: command.payload.templateKey,
      thread: command.target.thread.toUpperCase(),
      title: command.payload.title,
    },
  })
}

const saveWorkingCopy = async (
  command: Extract<
    TContentPublishCommand,
    { action: typeof CONTENT_PUBLISH_ACTION.SAVE_WORKING_COPY }
  >,
  options: TAdapterOptions,
): Promise<Response> => {
  const bodyBag = await publishContent(command.payload.content)
  return executeMutation({
    action: command.action,
    document: CONTENT_PUBLISH_OPERATIONS.saveWorkingCopy,
    field: 'saveWorkingCopy',
    options,
    variables: {
      ...(command.payload.itemEdits && { itemEdits: command.payload.itemEdits }),
      ...(command.payload.annotationNotes && { annotationNotes: command.payload.annotationNotes }),
      articleId: command.target.articleId,
      bodyBag: graphqlBodyBag(bodyBag),
      commandId: command.commandId,
      community: command.target.community,
      copyRight: command.payload.copyRight,
      digest: command.payload.digest,
      coverUrl: command.payload.coverUrl,
      coverUrlDark: command.payload.coverUrlDark,
      linkAddr: command.payload.linkAddr,
      revision: command.revision,
      slug: command.payload.slug,
      subtitle: command.payload.subtitle,
      tagIds: command.payload.tagIds,
      title: command.payload.title,
      templateKey: command.payload.templateKey,
      workingCopyId: command.target.workingCopyId,
    },
  })
}

const saveDocQueueCopy = async (
  command: Extract<
    TContentPublishCommand,
    { action: typeof CONTENT_PUBLISH_ACTION.SAVE_DOC_QUEUE_COPY }
  >,
  options: TAdapterOptions,
): Promise<Response> => {
  const bodyBag = await publishContent(command.payload.content)
  return executeMutation({
    action: command.action,
    document: CONTENT_PUBLISH_OPERATIONS.saveDocsQueueCopy,
    field: 'saveDocsQueueCopy',
    options,
    variables: {
      articleId: command.target.articleId,
      bodyBag: graphqlBodyBag(bodyBag),
      commandId: command.commandId,
      community: command.target.community,
      collectionId: command.target.collectionId,
      queueRevision: command.queueRevision,
      workingCopyRevision: command.revision,
      title: command.payload.title,
      subtitle: command.payload.subtitle,
      slug: command.payload.slug,
    },
  })
}

/** Authenticated same-origin Content Publisher HTTP boundary. */
export const handleContentPublishRequest = async (
  request: Request,
  options: THandlerOptions,
): Promise<Response> => {
  if (request.method !== 'POST')
    return failure(405, 'method_not_allowed', 'Only POST is supported.')
  const input = await readJson(request)
  if (input instanceof Response) return input
  const parsed = parseContentPublishCommand(input)
  if (!parsed.ok)
    return failure(422, 'invalid_request', 'Content publish command is invalid.', parsed.issues)

  const environment = options.environment ?? process.env
  const fetcher = options.fetcher ?? fetch
  try {
    const client =
      options.serviceAuthClient ||
      (serviceAuthClient ??= createServiceAuthClientFromEnv(environment, fetcher))
    ;(options.logger ?? console).info('content_publish_command', {
      action: parsed.value.action,
      commandId: parsed.value.commandId,
      delegatedUser: true,
      serviceClient: environment.SERVICE_AUTH_CLIENT_ID || 'configured-service-client',
      target: parsed.value.target,
    })
    switch (parsed.value.action) {
      case CONTENT_PUBLISH_ACTION.CREATE_COMMENT:
        return await createComment(parsed.value, {
          backendToken: options.backendToken,
          expectedAccount: request.headers.get(GROUPHER_EXPECTED_ACCOUNT_HEADER),
          environment,
          fetcher,
          serviceAuthClient: client,
        })
      case CONTENT_PUBLISH_ACTION.UPDATE_COMMENT:
        return await updateComment(parsed.value, {
          backendToken: options.backendToken,
          environment,
          fetcher,
          serviceAuthClient: client,
        })
      case CONTENT_PUBLISH_ACTION.CREATE_ARTICLE:
        return await createArticle(parsed.value, {
          backendToken: options.backendToken,
          environment,
          fetcher,
          serviceAuthClient: client,
        })
      case CONTENT_PUBLISH_ACTION.SAVE_WORKING_COPY:
        return await saveWorkingCopy(parsed.value, {
          backendToken: options.backendToken,
          environment,
          fetcher,
          serviceAuthClient: client,
        })
      case CONTENT_PUBLISH_ACTION.SAVE_DOC_QUEUE_COPY:
        return await saveDocQueueCopy(parsed.value, {
          backendToken: options.backendToken,
          environment,
          fetcher,
          serviceAuthClient: client,
        })
      case CONTENT_PUBLISH_ACTION.CREATE_AND_PUBLISH_ARTICLE:
        return await createAndPublishArticle(parsed.value, {
          backendToken: options.backendToken,
          environment,
          fetcher,
          serviceAuthClient: client,
        })
    }
  } catch (error) {
    if (error instanceof ArtimentPublisherError)
      return failure(error.status, error.code, error.message, error.diagnostics)
    console.error('content_publish_failed', {
      action: parsed.value.action,
      errorName: error instanceof Error ? error.name : 'UnknownError',
      message: error instanceof Error ? error.message : 'Unexpected publisher failure.',
    })
    return failure(502, 'publisher_unavailable', 'Content Publisher is temporarily unavailable.')
  }
}

/** Admits an installation origin before rendering customer text and forwarding a signed write. */
export const handleWidgetPostRequest = async (
  request: Request,
  options: Omit<THandlerOptions, 'backendToken'> = {},
): Promise<Response> => {
  const ids = new URL(request.url).searchParams.getAll('widgetId')
  const origin = request.headers.get('origin')
  if (
    ids.length !== 1 ||
    !/^w_[a-zA-Z0-9_-]{22}$/.test(ids[0]) ||
    !origin ||
    request.headers.has('cookie')
  ) {
    return failure(403, 'invalid_widget', 'Invalid installation or origin.')
  }

  const environment = options.environment ?? process.env
  const fetcher = options.fetcher ?? fetch
  const api = phoenixEndpoint(environment)
  const admission = new URL(WIDGET_GRAPHQL_ROUTE, api)
  admission.searchParams.set('widgetId', ids[0])
  const cors = await fetcher(admission, {
    method: 'OPTIONS',
    redirect: 'manual',
    headers: {
      origin,
      'access-control-request-method': 'POST',
      'access-control-request-headers': 'authorization,content-type',
    },
  })
  if (cors.status !== 204 || cors.headers.get('access-control-allow-origin') !== origin) {
    return failure(
      cors.status === 429 ? 429 : 403,
      'widget_unavailable',
      'Installation unavailable.',
    )
  }
  const headers = new Headers(RESPONSE_HEADERS)
  headers.set('vary', 'Origin')
  headers.set('access-control-allow-origin', origin)
  headers.set('access-control-allow-methods', 'POST')
  headers.set('access-control-allow-headers', 'Content-Type, Authorization')
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers })

  const token = /^Bearer ([^\s,]+)$/i.exec(request.headers.get('authorization') ?? '')?.[1]
  if (!token) return Response.json({ error: 'invalid_credential' }, { status: 401, headers })
  const input = await readJson(request)
  if (input instanceof Response) {
    input.headers.set('access-control-allow-origin', origin)
    input.headers.set('vary', 'Origin')
    return input
  }
  const reply = !!input && typeof input === 'object' && 'postInnerId' in input
  const positiveId = (id: unknown) => typeof id === 'number' && Number.isSafeInteger(id) && id > 0
  if (
    !input ||
    typeof input !== 'object' ||
    !('body' in input) ||
    typeof input.body !== 'string' ||
    !input.body.trim() ||
    !('path' in input) ||
    typeof input.path !== 'string' ||
    (reply
      ? !positiveId(input.postInnerId) ||
        ('commentInnerId' in input && !positiveId(input.commentInnerId)) ||
        'category' in input ||
        'visibility' in input
      : !('category' in input) ||
        !['idea', 'bug', 'qa', 'discussion', 'other', 'feature'].includes(String(input.category)) ||
        ('visibility' in input && !['public', 'admins_only'].includes(String(input.visibility))) ||
        'commentInnerId' in input) ||
    !('commandId' in input) ||
    typeof input.commandId !== 'string' ||
    ('attachments' in input &&
      (!Array.isArray(input.attachments) || input.attachments.length > 100)) ||
    ('annotations' in input &&
      (!Array.isArray(input.annotations) || input.annotations.length > 100)) ||
    Object.keys(input).some(
      (key) =>
        ![
          'body',
          'commandId',
          'path',
          'environment',
          'category',
          'visibility',
          'postInnerId',
          'commentInnerId',
          'annotations',
          'attachments',
        ].includes(key),
    )
  ) {
    return Response.json({ error: 'invalid_submission' }, { status: 400, headers })
  }
  const bodyBag = await publishContent({
    format: 'plate',
    value: input.body.split(/\r\n?|\n/).map((text) => ({
      type: 'p',
      children: [{ text }],
    })),
  })
  const auth =
    options.serviceAuthClient ??
    (serviceAuthClient ??= createServiceAuthClientFromEnv(environment, fetcher))
  const action = reply
    ? CONTENT_PUBLISH_ACTION.CREATE_COMMENT
    : CONTENT_PUBLISH_ACTION.CREATE_AND_PUBLISH_ARTICLE
  const historyScope = CONTENT_HISTORY_ORIGIN_SCOPE_BY_ACTION[action]
  const service = await auth.getToken({
    resource: CONTENT_PUBLISH_RESOURCE,
    scopes: [CONTENT_SCOPE_BY_ACTION[action], ...(historyScope ? [historyScope] : [])],
  })
  const response = await fetcher(
    new URL('/api/widgets/' + ids[0] + '/publisher/' + (reply ? 'comments' : 'posts'), api),
    {
      method: 'POST',
      redirect: 'manual',
      cache: 'no-store',
      headers: {
        origin,
        authorization: 'Bearer ' + service,
        'content-type': 'application/json',
        'x-groupher-widget-submission': token,
      },
      body: JSON.stringify({
        bodyBag,
        path: input.path,
        ...('environment' in input && { environment: input.environment }),
        commandId: input.commandId,
        ...(reply
          ? {
              postInnerId: input.postInnerId,
              ...('commentInnerId' in input && { commentInnerId: input.commentInnerId }),
            }
          : 'category' in input && {
              category: input.category,
              ...('visibility' in input && { visibility: input.visibility }),
            }),
        attachments: 'attachments' in input ? input.attachments : [],
        annotations: 'annotations' in input ? input.annotations : [],
      }),
    },
  )
  if (response.status >= 300 && response.status < 400)
    return Response.json({ error: 'publisher_unavailable' }, { status: 502, headers })
  headers.set('content-type', 'application/json')
  return new Response(response.body, { status: response.status, headers })
}
