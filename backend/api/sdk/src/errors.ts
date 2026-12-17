export type ApiSdkErrorOptions = {
  code?: string
  document?: string
  status?: number
  details?: unknown
  cause?: unknown
}

/** A typed failure raised by the SDK before a host can interpret a business result. */
export class ApiSdkError extends Error {
  readonly code: string
  readonly document?: string
  readonly status?: number
  readonly details?: unknown

  constructor(message: string, options: ApiSdkErrorOptions = {}) {
    super(message, options.cause === undefined ? undefined : { cause: options.cause })
    this.name = 'ApiSdkError'
    this.code = options.code ?? 'api_sdk_error'
    this.document = options.document
    this.status = options.status
    this.details = options.details
  }
}
