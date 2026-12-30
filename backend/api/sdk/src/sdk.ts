import { ApiSdkError } from './errors.ts'
import {
  executeGraphQL,
  type ArticleWorkingCopy,
  type Community,
  type CommunityAdminMembership,
  type CommunityAdminRequest,
  type CommunityLifecycle,
  type ConfirmDocImportVariables,
  type CreateCommunityVariables,
  type Credential,
  type DecideCommunityAdminRequestVariables,
  type GraphQLTransport,
  type ImportJob,
  type ImportJobVariables,
  type InviteCommunityAdminVariables,
  type RemoveCommunityAdminVariables,
  type RequestCommunityDestroyVariables,
  type RetryDocImportVariables,
  type SelectDocImportTargetsVariables,
  type StartDocImportVariables,
  type UpdateCommunityAdminPermissionsVariables,
  type Viewer,
} from './graphql.ts'
import {
  executePublisherRequest,
  type ArticleCreateAndPublishCommand,
  type ArticlePublishCommand,
  type ArticlePublishPayload,
  type CommentPublishCommand,
  type PublisherCommand,
} from './publisher.ts'

export type ApiSdkOptions = {
  /** Host-selected GraphQL endpoint, for example an HTTPS origin or a managed loopback URL. */
  endpoint?: string | URL
  /** Host-selected formal Publisher endpoint, including `/api/content/publish`. */
  publisherEndpoint?: string | URL
  graphqlTransport?: GraphQLTransport
  publisherTransport?: GraphQLTransport
  graphqlTimeoutMs?: number
  publisherTimeoutMs?: number
}

export type BusinessOperationVariables = {
  'community.create': CreateCommunityVariables
  'community.request-destroy': RequestCommunityDestroyVariables
  'admin.invite': InviteCommunityAdminVariables
  'admin.accept': DecideCommunityAdminRequestVariables
  'admin.set-permissions': UpdateCommunityAdminPermissionsVariables
  'admin.remove': RemoveCommunityAdminVariables
}

export type BusinessOperationResult = {
  'community.create': Community
  'community.request-destroy': CommunityLifecycle
  'admin.invite': CommunityAdminRequest
  'admin.accept': CommunityAdminRequest
  'admin.set-permissions': CommunityAdminMembership
  'admin.remove': unknown
}

export type BusinessOperation = keyof BusinessOperationVariables

export const BUSINESS_OPERATIONS = [
  'community.create',
  'community.request-destroy',
  'admin.invite',
  'admin.accept',
  'admin.set-permissions',
  'admin.remove',
] as const satisfies readonly BusinessOperation[]

const businessDocuments: Record<BusinessOperation, string> = {
  'community.create': 'community/create_community',
  'community.request-destroy': 'community/request_destroy_community',
  'admin.invite': 'admin/create_community_admin_request',
  'admin.accept': 'admin/decide_community_admin_request',
  'admin.set-permissions': 'admin/update_community_admin_permissions',
  'admin.remove': 'admin/remove_community_admin',
}

export function isBusinessOperation(command: string): command is BusinessOperation {
  return Object.hasOwn(businessDocuments, command)
}

function parseEndpoint(value: string | URL, label: string): URL {
  let endpoint: URL
  try {
    endpoint = value instanceof URL ? new URL(value) : new URL(value)
  } catch (cause) {
    throw new ApiSdkError(`${label} must be an absolute URL.`, {
      code: 'invalid_endpoint',
      cause,
    })
  }
  if (endpoint.protocol !== 'http:' && endpoint.protocol !== 'https:')
    throw new ApiSdkError(`${label} must use HTTP or HTTPS.`, { code: 'invalid_endpoint' })
  return endpoint
}

class GroupherApiSdk {
  readonly #endpoint?: URL
  readonly #publisherEndpoint?: URL
  readonly #graphqlTransport: GraphQLTransport
  readonly #publisherTransport: GraphQLTransport
  readonly #graphqlTimeoutMs: number
  readonly #publisherTimeoutMs: number

  constructor(options: ApiSdkOptions) {
    this.#endpoint =
      options.endpoint === undefined
        ? undefined
        : parseEndpoint(options.endpoint, 'GraphQL endpoint')
    this.#publisherEndpoint =
      options.publisherEndpoint === undefined
        ? undefined
        : parseEndpoint(options.publisherEndpoint, 'Publisher endpoint')
    this.#graphqlTransport = options.graphqlTransport ?? ((url, init) => fetch(url, init))
    this.#publisherTransport = options.publisherTransport ?? ((url, init) => fetch(url, init))
    this.#graphqlTimeoutMs = options.graphqlTimeoutMs ?? 120_000
    this.#publisherTimeoutMs = options.publisherTimeoutMs ?? 60_000
  }

  #request<T>(
    document: string,
    variables: Record<string, unknown>,
    credential: Credential,
  ): Promise<T> {
    if (!this.#endpoint)
      throw new ApiSdkError('The GraphQL endpoint is not configured.', {
        code: 'graphql_endpoint_missing',
      })
    return executeGraphQL<T>({
      endpoint: this.#endpoint,
      document,
      variables,
      credential,
      transport: this.#graphqlTransport,
      timeoutMs: this.#graphqlTimeoutMs,
    })
  }

  viewer(credential: Credential): Promise<Viewer> {
    return this.#request<Viewer>('user/current_user', {}, credential)
  }

  articleWorkingCopies(
    input: { articleId: string; community: string },
    credential: Credential,
  ): Promise<ArticleWorkingCopy[]> {
    return this.#request<ArticleWorkingCopy[]>(
      'article/list_working_copies',
      { articleId: input.articleId, community: input.community },
      credential,
    )
  }

  importJob(variables: ImportJobVariables, credential: Credential): Promise<ImportJob> {
    return this.#request<ImportJob>('import/import_job', variables, credential)
  }

  startDocImport(variables: StartDocImportVariables, credential: Credential): Promise<ImportJob> {
    return this.#request<ImportJob>('import/start_doc_import', variables, credential)
  }

  cancelDocImport(variables: ImportJobVariables, credential: Credential): Promise<ImportJob> {
    return this.#request<ImportJob>('import/cancel_doc_import', variables, credential)
  }

  retryDocImport(variables: RetryDocImportVariables, credential: Credential): Promise<ImportJob> {
    return this.#request<ImportJob>('import/retry_doc_import', variables, credential)
  }

  selectDocImportTargets(
    variables: SelectDocImportTargetsVariables,
    credential: Credential,
  ): Promise<ImportJob> {
    return this.#request<ImportJob>('import/select_doc_import_targets', variables, credential)
  }

  confirmDocImport(
    variables: ConfirmDocImportVariables,
    credential: Credential,
  ): Promise<ImportJob> {
    return this.#request<ImportJob>('import/confirm_doc_import', variables, credential)
  }

  createCommunity(variables: CreateCommunityVariables, credential: Credential): Promise<Community> {
    return this.#request<Community>('community/create_community', variables, credential)
  }

  requestCommunityDestroy(
    variables: RequestCommunityDestroyVariables,
    credential: Credential,
  ): Promise<CommunityLifecycle> {
    return this.#request<CommunityLifecycle>(
      'community/request_destroy_community',
      variables,
      credential,
    )
  }

  inviteCommunityAdmin(
    variables: InviteCommunityAdminVariables,
    credential: Credential,
  ): Promise<CommunityAdminRequest> {
    return this.#request<CommunityAdminRequest>(
      'admin/create_community_admin_request',
      variables,
      credential,
    )
  }

  decideCommunityAdminRequest(
    variables: DecideCommunityAdminRequestVariables,
    credential: Credential,
  ): Promise<CommunityAdminRequest> {
    return this.#request<CommunityAdminRequest>(
      'admin/decide_community_admin_request',
      variables,
      credential,
    )
  }

  updateCommunityAdminPermissions(
    variables: UpdateCommunityAdminPermissionsVariables,
    credential: Credential,
  ): Promise<CommunityAdminMembership> {
    return this.#request<CommunityAdminMembership>(
      'admin/update_community_admin_permissions',
      variables,
      credential,
    )
  }

  removeCommunityAdmin(
    variables: RemoveCommunityAdminVariables,
    credential: Credential,
  ): Promise<unknown> {
    return this.#request<unknown>('admin/remove_community_admin', variables, credential)
  }

  executeBusinessOperation<TOperation extends BusinessOperation>(
    operation: TOperation,
    variables: BusinessOperationVariables[TOperation],
    credential: Credential,
  ): Promise<BusinessOperationResult[TOperation]> {
    switch (operation) {
      case 'community.create':
        return this.createCommunity(variables as CreateCommunityVariables, credential) as Promise<
          BusinessOperationResult[TOperation]
        >
      case 'community.request-destroy':
        return this.requestCommunityDestroy(
          variables as RequestCommunityDestroyVariables,
          credential,
        ) as Promise<BusinessOperationResult[TOperation]>
      case 'admin.invite':
        return this.inviteCommunityAdmin(
          variables as InviteCommunityAdminVariables,
          credential,
        ) as Promise<BusinessOperationResult[TOperation]>
      case 'admin.accept':
        return this.decideCommunityAdminRequest(
          variables as DecideCommunityAdminRequestVariables,
          credential,
        ) as Promise<BusinessOperationResult[TOperation]>
      case 'admin.set-permissions':
        return this.updateCommunityAdminPermissions(
          variables as UpdateCommunityAdminPermissionsVariables,
          credential,
        ) as Promise<BusinessOperationResult[TOperation]>
      case 'admin.remove':
        return this.removeCommunityAdmin(
          variables as RemoveCommunityAdminVariables,
          credential,
        ) as Promise<BusinessOperationResult[TOperation]>
      default:
        throw new ApiSdkError(`Unsupported business operation: ${String(operation)}.`, {
          code: 'unsupported_business_operation',
        })
    }
  }

  async publish(command: PublisherCommand, credential: Credential): Promise<Response> {
    if (!this.#publisherEndpoint)
      throw new ApiSdkError('The Publisher endpoint is not configured.', {
        code: 'publisher_endpoint_missing',
      })
    return executePublisherRequest({
      endpoint: this.#publisherEndpoint,
      command,
      credential,
      transport: this.#publisherTransport,
      timeoutMs: this.#publisherTimeoutMs,
    })
  }

  createArticleDraft(input: ArticlePublishCommand, credential: Credential): Promise<Response> {
    return this.publish({ ...input, action: 'article.create' }, credential)
  }

  createAndPublishArticle(
    input: ArticlePublishCommand & { payload: ArticlePublishPayload & { title: string } },
    credential: Credential,
  ): Promise<Response> {
    return this.publish(
      { ...input, action: 'article.create_and_publish' } as ArticleCreateAndPublishCommand,
      credential,
    )
  }

  createComment(
    input: Omit<CommentPublishCommand, 'action'>,
    credential: Credential,
  ): Promise<Response> {
    return this.publish({ ...input, action: 'comment.create' }, credential)
  }

  replyComment(
    input: Omit<CommentPublishCommand, 'action'> & {
      target: CommentPublishCommand['target'] & { parentId: string | number }
    },
    credential: Credential,
  ): Promise<Response> {
    return this.publish({ ...input, action: 'comment.create' }, credential)
  }
}

export type ApiSdk = GroupherApiSdk

export function createApiSdk(options: ApiSdkOptions = {}): ApiSdk {
  return new GroupherApiSdk(options)
}
