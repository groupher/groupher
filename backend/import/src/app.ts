/**
 * Import HTTP 入口按路由校验服务身份及用户委托。
 *
 * Hono 请求 -> 身份校验 -> 导入处理器
 */
import { GROUPHER_USER_AUTHORIZATION_HEADER } from '@groupher/contracts/headers'
import { API_ROUTE } from '@groupher/route-contract'
import {
  bearerToken,
  createServiceAuthVerifier,
  serviceTokenErrorStatus,
  type TServiceAuthVerifier,
} from '@groupher/service/auth'
import { createHealthResponse } from '@groupher/service/health'
import { jsonResponse } from '@groupher/service/http'
import { Hono } from 'hono'

import { resolveDelegationSubject } from './lib/groupherGraphql'
import { ArchiveTrace, isTimeout } from './lib/import/archiveDiagnostics'

type TAuthenticatedOptions = {
  backendToken: string
  serviceSubject: string
  userRef: string
}

type THandlers = {
  importDocument: (request: Request, options: TAuthenticatedOptions) => Promise<Response>
  dispatch: (request: Request, operation: 'dispatch' | 'status') => Promise<Response>
  uploadArchive: (request: Request, backendToken: string, trace: ArchiveTrace) => Promise<Response>
  differenceBody: (request: Request) => Promise<Response>
  packageFile: (request: Request) => Promise<Response>
  savePreview: (request: Request) => Promise<Response>
  exportDocs: (request: Request) => Promise<Response>
}

type TOptions = {
  environment?: Record<string, string | undefined>
  handlers?: Partial<THandlers>
  resolveDelegationSubject?: (backendToken: string, trace?: ArchiveTrace) => Promise<string | null>
  serviceTokenVerifier?: TServiceAuthVerifier
  dispatchTokenVerifier?: TServiceAuthVerifier
}

const missingHandler = (name: string) => async (): Promise<Response> =>
  json(
    {
      error: {
        code: 'handler_unavailable',
        message: `Import handler ${name} is not configured.`,
      },
      ok: false,
    },
    503,
  )

const defaultHandlers = {
  importDocument: missingHandler('importDocument'),
  dispatch: missingHandler('dispatch'),
  uploadArchive: missingHandler('uploadArchive'),
  differenceBody: missingHandler('differenceBody'),
  packageFile: missingHandler('packageFile'),
  savePreview: missingHandler('savePreview'),
  exportDocs: missingHandler('exportDocs'),
}

const json = jsonResponse

const resolveAuthOptions = async (
  request: Request,
  verifier: TServiceAuthVerifier,
  resolveSubject: (backendToken: string, trace?: ArchiveTrace) => Promise<string | null>,
  trace?: ArchiveTrace,
): Promise<TAuthenticatedOptions | Response> => {
  const serviceToken = bearerToken(request.headers.get('authorization') || undefined)
  const delegatedAuthorization = request.headers.get(GROUPHER_USER_AUTHORIZATION_HEADER)
  const backendToken = delegatedAuthorization?.startsWith('Bearer ')
    ? delegatedAuthorization.slice(7).trim()
    : ''
  if (!backendToken.trim()) {
    trace?.record('denied', 401)
    return json(
      {
        error: { code: 'unauthorized', message: 'Authentication is required.' },
        ok: false,
      },
      401,
    )
  }

  if (!serviceToken) {
    trace?.record('denied', 401)
    return json({ error: { code: 'unauthorized' }, ok: false }, 401)
  }
  try {
    const actor = await verifier.verify(serviceToken, 'docs:import:proxy')
    if (actor.subject !== 'service:workspace') {
      trace?.record('denied', 403)
      return json({ error: { code: 'forbidden' }, ok: false }, 403)
    }
  } catch (error) {
    const status = serviceTokenErrorStatus(error)
    trace?.record(isTimeout(error) ? 'timeout' : 'denied', status)
    return json(
      { error: { code: status === 403 ? 'forbidden' : 'unauthorized' }, ok: false },
      status,
    )
  }

  trace?.record('complete')
  trace?.begin('delegation')
  let failed = false
  const userRef = await resolveSubject(backendToken, trace).catch((error) => {
    failed = true
    trace?.record(isTimeout(error) ? 'timeout' : 'service_error')
    return null
  })
  if (!userRef) {
    if (!failed) trace?.record('denied', 401)
    return json(
      {
        error: { code: 'unauthorized', message: 'The delegated user credential is invalid.' },
        ok: false,
      },
      401,
    )
  }

  trace?.record('complete')
  return {
    backendToken: backendToken.trim(),
    serviceSubject: 'service:workspace',
    userRef,
  }
}

/** Creates the import application with injectable runtime dependencies. */
export const createApp = ({
  environment = process.env,
  handlers = {},
  resolveDelegationSubject: resolveSubject = resolveDelegationSubject,
  serviceTokenVerifier,
  dispatchTokenVerifier,
}: TOptions = {}) => {
  const app = new Hono()
  const resolvedHandlers: THandlers = { ...defaultHandlers, ...handlers } as THandlers
  const verifierFor = (audience: string) =>
    createServiceAuthVerifier({
      audience,
      issuer: environment.SERVICE_AUTH_ISSUER || 'https://auth.groupher.com',
      jwksUrl:
        environment.SERVICE_AUTH_JWKS_URL || 'https://auth.groupher.com/.well-known/jwks.json',
    })
  const verifier = serviceTokenVerifier || verifierFor('import:internal-api')
  const dispatchVerifier = dispatchTokenVerifier || verifierFor('worker:import-api')

  app.get('/health', (context) =>
    context.json(
      createHealthResponse({
        environment: environment.ENVIRONMENT || environment.NODE_ENV,
        service: 'import',
      }),
    ),
  )

  app.post(API_ROUTE.ARTIMENT_IMPORT, async (context) => {
    const options = await resolveAuthOptions(context.req.raw, verifier, resolveSubject)
    if (options instanceof Response) return options
    return resolvedHandlers.importDocument(context.req.raw, options)
  })

  const noStore = async (context: import('hono').Context, next: () => Promise<void>) => {
    await next()
    context.header('Cache-Control', 'private, no-store')
  }
  app.use('/api/docs/import/archives', noStore)
  app.use('/internal/import/*', noStore)
  app.post('/api/docs/import/archives', async (context) => {
    const trace = new ArchiveTrace()
    trace.begin('verify')
    const options = await resolveAuthOptions(context.req.raw, verifier, resolveSubject, trace)
    if (options instanceof Response) {
      const errorCode =
        options.status === 403 ? 'import_forbidden' : 'import_service_principal_invalid'
      return json({ errorCode, retryable: false }, options.status)
    }
    return resolvedHandlers.uploadArchive(context.req.raw, options.backendToken, trace)
  })

  for (const operation of [
    'dispatch',
    'status',
    'package-file',
    'difference-body',
    'preview',
    'export',
  ] as const) {
    app.post('/internal/import/' + operation, async (context) => {
      const request = context.req.raw
      const token = bearerToken(request.headers.get('authorization') || undefined)
      const denied = () =>
        json({ errorCode: 'import_service_principal_invalid', retryable: false }, 401)
      if (!token || request.headers.has(GROUPHER_USER_AUTHORIZATION_HEADER)) return denied()
      try {
        const actor = await dispatchVerifier.verify(token, 'import:dispatch')
        if (actor.subject !== 'service:phoenix' || actor.audience !== 'worker:import-api') {
          return denied()
        }
      } catch {
        return denied()
      }
      if (operation === 'export') return resolvedHandlers.exportDocs(request)
      if (operation === 'preview') return resolvedHandlers.savePreview(request)
      if (operation === 'difference-body') return resolvedHandlers.differenceBody(request)
      if (operation === 'package-file') return resolvedHandlers.packageFile(request)
      return resolvedHandlers.dispatch(request, operation)
    })
  }
  return app
}

export default createApp()
