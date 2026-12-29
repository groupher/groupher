import { realpathSync } from 'node:fs'
import { readFile, readdir } from 'node:fs/promises'
import { createRequire } from 'node:module'
import path from 'node:path'

import { parse } from 'graphql'

import { replayIconDistribution } from './bundle-distribution.mjs'
import { readJson } from './bundle-evidence.mjs'

const repoRoot = path.resolve(import.meta.dirname, '../../..')
const allowedBindingNames = new Set([
  'WORKSPACE_DEFAULT_COMMUNITY',
  'GRAPHQL_ENDPOINT',
  'SERVICE_AUTH_CLIENT_ID',
  'SERVICE_AUTH_CLIENT_SECRET',
  'SERVICE_AUTH_ISSUER',
  'SERVICE_AUTH_JWKS_URL',
  'SERVICE_AUTH_TOKEN_ENDPOINT',
])
const localHost = /^(?:127\.0\.0\.1|localhost|(?:[a-z0-9-]+\.)+localhost)$/

function localEndpoint(value, key) {
  const url = new URL(value)
  if (
    !localHost.test(url.hostname) ||
    !['http:', 'https:'].includes(url.protocol) ||
    url.username ||
    url.password
  ) {
    throw new Error(
      `Production artifact replay binding ${key} must point to a local fixture service`,
    )
  }
  return url
}

export async function readOnlyGraphql(body) {
  const input = JSON.parse(Buffer.from(body).toString('utf8'))
  if (typeof input.query !== 'string') return false
  const operations = parse(input.query).definitions.filter(
    (definition) => definition.kind === 'OperationDefinition',
  )
  return operations.length > 0 && operations.every((definition) => definition.operation === 'query')
}

export async function replayPlatformGraphql(request, graphqlEndpoint) {
  const endpoint = new URL('/graphql', localEndpoint(graphqlEndpoint, 'GRAPHQL_ENDPOINT'))
  const headers = new Headers()
  const received = await request.allHeaders()
  for (const name of [
    'accept',
    'content-type',
    'origin',
    'user-agent',
    'x-groupher-csrf',
    'x-groupher-expected-account',
  ]) {
    if (received[name]) headers.set(name, received[name])
  }
  const auth = received.cookie
    ?.split(';')
    .map((cookie) => cookie.trim())
    .find((cookie) => cookie.startsWith('groupher-auth.token='))
  if (auth) headers.set('cookie', auth)
  headers.set('x-forwarded-host', 'groupher.com')
  headers.set('x-forwarded-proto', 'https')
  const body = request.postDataBuffer()
  if (
    request.method() === 'POST' &&
    (!headers.get('content-type')?.startsWith('application/json') ||
      headers.get('x-groupher-csrf') !== '1')
  ) {
    return new Response('The platform route requires GraphQL JSON and CSRF proof', { status: 400 })
  }
  if (request.method() === 'GET') {
    endpoint.search = new URL(request.url()).search
  }
  try {
    const query = body ?? JSON.stringify({ query: endpoint.searchParams.get('query') })
    if (!(await readOnlyGraphql(query)))
      return new Response('Production artifact replay GraphQL is query-only', { status: 405 })
    return await fetch(endpoint, { method: request.method(), headers, body, redirect: 'error' })
  } catch {
    return new Response('Local platform fixture failed', { status: 502 })
  }
}

export async function createSsrReplay(artifacts, profile) {
  const metadata = await readJson(path.join(path.dirname(artifacts.server), 'worker.config.json'))
  const entry = metadata.manifest.mainModule
  const graph = await readdir(artifacts.server, { recursive: true, withFileTypes: true })
  const modules = [
    { type: 'ESModule', path: path.join(artifacts.server, entry) },
    ...graph
      .filter((row) => row.isFile() && row.name.endsWith('.js'))
      .map((row) => path.join(row.parentPath, row.name))
      .filter((file) => file !== path.join(artifacts.server, entry))
      .map((file) => ({ type: 'ESModule', path: file })),
  ]

  const bindings = { ...profile.bindings }
  for (const [name, variable] of Object.entries(profile.envBindings ?? {})) {
    if (!/^ICONS_BUNDLE_[A-Z0-9_]+$/.test(variable) || !process.env[variable]) {
      throw new Error(`Missing private diagnostics environment binding for ${name}`)
    }
    bindings[name] = process.env[variable]
  }
  for (const name of Object.keys(bindings)) {
    if (!allowedBindingNames.has(name)) throw new Error(`Unknown fixture binding ${name}`)
  }
  const usesResearchFixture = metadata.name === 'inspire-me'
  const graphql = usesResearchFixture
    ? undefined
    : localEndpoint(bindings.GRAPHQL_ENDPOINT, 'GRAPHQL_ENDPOINT')
  const browserGraphql = graphql && new URL('/graphql', graphql)
  const token = bindings.SERVICE_AUTH_TOKEN_ENDPOINT
    ? localEndpoint(bindings.SERVICE_AUTH_TOKEN_ENDPOINT, 'SERVICE_AUTH_TOKEN_ENDPOINT')
    : null
  const jwks = bindings.SERVICE_AUTH_JWKS_URL
    ? localEndpoint(bindings.SERVICE_AUTH_JWKS_URL, 'SERVICE_AUTH_JWKS_URL')
    : null
  if (bindings.SERVICE_AUTH_ISSUER)
    localEndpoint(bindings.SERVICE_AUTH_ISSUER, 'SERVICE_AUTH_ISSUER')

  const require = createRequire(
    realpathSync(path.join(repoRoot, 'ops/status/node_modules/miniflare/package.json')),
  )
  const { Miniflare, convertV4MiniflareOptions } = require('miniflare')
  return new Miniflare(
    convertV4MiniflareOptions({
      modules,
      modulesRoot: artifacts.server,
      compatibilityDate: metadata.compatibilityDate,
      compatibilityFlags: metadata.compatibilityFlags,
      cf: false,
      bindings: { NODE_ENV: 'production', ...bindings },
      ...(usesResearchFixture && {
        serviceBindings: {
          async ASSETS(request) {
            const filename = new URL(request.url).pathname
            if (
              request.method !== 'GET' ||
              !/^\/feedback-platforms\/[a-z0-9-]+\.json$/.test(filename)
            )
              return new Response('Not Found', { status: 404 })
            try {
              const body = await readFile(path.join(artifacts.client, filename))
              return new Response(body, { headers: { 'content-type': 'application/json' } })
            } catch (error) {
              if (error.code === 'ENOENT') return new Response('Not Found', { status: 404 })
              throw error
            }
          },
        },
      }),
      async outboundService(request) {
        const method = request.method
        const address = new URL(request.url)
        if (address.origin === 'https://icons.groupher.com' && ['GET', 'HEAD'].includes(method)) {
          const response = await replayIconDistribution(
            artifacts.iconDirectory,
            artifacts.iconInventory,
            address.pathname,
          )
          return response ?? new Response('Frozen Icons resource not found', { status: 404 })
        }
        address.search = ''
        const isGraphql = [graphql?.href, browserGraphql?.href].includes(address.href)
        const allowed = isGraphql || [token?.href, jwks?.href].includes(address.href)
        if (!allowed || !['GET', 'HEAD', 'POST'].includes(method)) {
          return new Response('Outbound endpoint was not declared for this fixture', {
            status: 502,
          })
        }

        try {
          const body = method === 'POST' ? Buffer.from(await request.arrayBuffer()) : undefined
          if (isGraphql && (!body || !(await readOnlyGraphql(body)))) {
            return new Response('Production artifact replay GraphQL is query-only', { status: 405 })
          }
          const headers = new Headers(Array.from(request.headers.entries()))
          for (const header of ['accept-encoding', 'content-length', 'connection', 'host'])
            headers.delete(header)
          return await fetch(request.url, { method, body, headers, redirect: 'error' })
        } catch {
          return new Response('Local fixture service failed', { status: 502 })
        }
      },
    }),
  )
}
