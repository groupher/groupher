import { createHash, randomBytes } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { addMocksToSchema } from '@graphql-tools/mock'
import { makeExecutableSchema } from '@graphql-tools/schema'
import { createHandler } from 'graphql-http/lib/use/http'

import {
  expireAccessTokens,
  expireAuthRegistrations,
  getAuthState,
  recordProtectedRequest,
  resetAuthState,
} from './auth-state.js'
import { mocks, resolvers, setThirdPartyAnalyticsScenario } from './mocks.js'

const __filename = fileURLToPath(import.meta.url)
const __dirname = path.dirname(__filename)

const PORT = Number(process.env.MOCK_GRAPHQL_PORT ?? process.env.PORT ?? 4001)
const GRAPHQL_PATH = process.env.MOCK_GRAPHQL_PATH ?? '/graphql'
const AUTH_E2E_ENABLED = process.env.E2E_AUTH_STACK === '1'

const schemaPath = (() => {
  const envPath = process.env.SCHEMA_PATH
  if (envPath) return path.resolve(process.cwd(), envPath)

  const preferred = path.resolve(__dirname, '../schema.graphql')
  if (existsSync(preferred)) return preferred

  // Backward compatible fallback (repo had schema in other locations before)
  return path.resolve(__dirname, '../../../backend/api/schema.graphql')
})()

const typeDefs = readFileSync(schemaPath, 'utf8')
const schema = makeExecutableSchema({ typeDefs, resolvers })
const mockedSchema = addMocksToSchema({ schema, mocks, preserveResolvers: true })

const handler = createHandler({
  schema: mockedSchema,
  onOperation(_req, args) {
    const op = args.operationName ?? 'anonymous'
    console.log(`[mock-graphql] ${op}`)
  },
})

const renderGraphiQL = (endpointPath) => `<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width,initial-scale=1" />
    <title>GraphQL Mock Console</title>
    <style>
      :root { color-scheme: light; }
      body { margin: 0; font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, "Liberation Mono", "Courier New", monospace; }
      .wrap { padding: 16px; max-width: 1100px; margin: 0 auto; }
      .row { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
      @media (max-width: 900px) { .row { grid-template-columns: 1fr; } }
      textarea { width: 100%; min-height: 260px; padding: 12px; box-sizing: border-box; border: 1px solid #e5e7eb; border-radius: 8px; }
      pre { width: 100%; min-height: 260px; padding: 12px; box-sizing: border-box; background: #0b1020; color: #dbeafe; border-radius: 8px; overflow: auto; margin: 0; }
      .top { display: flex; gap: 8px; align-items: center; justify-content: space-between; margin-bottom: 12px; }
      button { padding: 10px 12px; border-radius: 8px; border: 1px solid #111827; background: #111827; color: #fff; cursor: pointer; }
      button:disabled { opacity: .6; cursor: not-allowed; }
      .meta { color: #6b7280; font-size: 12px; }
      code { background: #f3f4f6; padding: 2px 6px; border-radius: 6px; }
    </style>
  </head>
  <body>
    <div class="wrap">
      <div class="top">
        <div>
          <div><strong>Groupher Mock GraphQL</strong></div>
          <div class="meta">POST <code>${endpointPath}</code> · GET <code>/health</code></div>
        </div>
        <button id="run">Run</button>
      </div>

      <div class="row">
        <div>
          <div class="meta" style="margin: 0 0 6px 2px;">Query</div>
          <textarea id="query">query Demo {
  community(slug: "home") {
    slug
    title
  }
  postPage(filter: { community: "home" }, pagi: {offset: {page: 1, size: 20}}) {
    pageInfo {
      __typename
      ... on OffsetPageInfo { totalCount page totalPages }
    }
    entries {
      innerId
      title
    }
  }
}</textarea>
          <div class="meta" style="margin: 10px 0 6px 2px;">Variables (JSON)</div>
          <textarea id="vars" style="min-height: 120px;">{}</textarea>
        </div>
        <div>
          <div class="meta" style="margin: 0 0 6px 2px;">Response</div>
          <pre id="out">Ready.</pre>
        </div>
      </div>
    </div>

    <script>
      const endpoint = ${JSON.stringify(endpointPath)}
      const btn = document.getElementById('run')
      const queryEl = document.getElementById('query')
      const varsEl = document.getElementById('vars')
      const outEl = document.getElementById('out')

      const pretty = (v) => {
        try { return JSON.stringify(v, null, 2) } catch { return String(v) }
      }

      btn.addEventListener('click', async () => {
        btn.disabled = true
        outEl.textContent = 'Loading...'

        let variables = {}
        try {
          variables = JSON.parse(varsEl.value || '{}')
        } catch (e) {
          outEl.textContent = 'Variables JSON parse error: ' + e.message
          btn.disabled = false
          return
        }

        try {
          const res = await fetch(endpoint, {
            method: 'POST',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify({ query: queryEl.value, variables }),
          })
          const json = await res.json()
          outEl.textContent = pretty(json)
        } catch (e) {
          outEl.textContent = 'Request failed: ' + e.message
        } finally {
          btn.disabled = false
        }
      })
    </script>
  </body>
</html>
`

const setCORS = (req, res) => {
  const origin = req.headers.origin
  res.setHeader('Access-Control-Allow-Origin', origin ?? '*')
  res.setHeader('Vary', 'Origin')
  res.setHeader('Access-Control-Allow-Credentials', 'true')
  res.setHeader('Access-Control-Allow-Headers', 'content-type, authorization')
  res.setHeader('Access-Control-Allow-Methods', 'GET,POST,OPTIONS')
}

const readJsonBody = (req) =>
  new Promise((resolve, reject) => {
    let body = ''

    req.on('data', (chunk) => {
      body += chunk
    })

    req.on('end', () => {
      try {
        resolve(body ? JSON.parse(body) : {})
      } catch (error) {
        reject(error)
      }
    })

    req.on('error', reject)
  })

const hasAccessCookie = (cookieHeader) =>
  (cookieHeader || '').split(';').some((part) => part.trim().startsWith('groupher-auth.token='))

const oauthCodes = new Map()
createServer((req, res) => {
  setCORS(req, res)

  if (req.method === 'OPTIONS') {
    res.statusCode = 204
    res.end()
    return
  }

  if (req.url === '/health') {
    res.statusCode = 200
    res.setHeader('content-type', 'application/json; charset=utf-8')
    res.end(JSON.stringify({ ok: true }))
    return
  }

  if (req.method === 'POST' && req.url === '/__e2e/third-party-analytics') {
    readJsonBody(req)
      .then((body) => {
        setThirdPartyAnalyticsScenario(body?.scenario ?? 'none')
        res.statusCode = 200
        res.setHeader('content-type', 'application/json; charset=utf-8')
        res.end(JSON.stringify({ ok: true, scenario: body?.scenario ?? 'none' }))
      })
      .catch((error) => {
        res.statusCode = 400
        res.setHeader('content-type', 'application/json; charset=utf-8')
        res.end(JSON.stringify({ ok: false, error: error.message }))
      })
    return
  }

  if (AUTH_E2E_ENABLED && req.method === 'POST' && req.url === '/__e2e/auth/reset') {
    resetAuthState()
    oauthCodes.clear()
    res.statusCode = 200
    res.setHeader('content-type', 'application/json; charset=utf-8')
    res.end(JSON.stringify({ ok: true }))
    return
  }

  if (AUTH_E2E_ENABLED && req.method === 'GET' && req.url === '/__e2e/auth/state') {
    res.statusCode = 200
    res.setHeader('content-type', 'application/json; charset=utf-8')
    res.end(JSON.stringify(getAuthState()))
    return
  }

  if (AUTH_E2E_ENABLED && req.method === 'POST' && req.url === '/__e2e/auth/expire-registration') {
    expireAuthRegistrations()
    res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify({ ok: true }))
    return
  }

  if (AUTH_E2E_ENABLED && req.method === 'POST' && req.url === '/__e2e/auth/expire-access') {
    expireAccessTokens()
    res.statusCode = 200
    res.setHeader('content-type', 'application/json; charset=utf-8')
    res.end(JSON.stringify({ ok: true }))
    return
  }

  if (AUTH_E2E_ENABLED && req.method === 'GET' && req.url?.startsWith('/mock-oauth/authorize?')) {
    const url = new URL(req.url, `http://${req.headers.host}`)
    const redirect = url.searchParams.get('redirect_uri')
    const challenge = url.searchParams.get('code_challenge')
    if (
      !redirect ||
      !challenge ||
      url.searchParams.get('client_id') !== 'e2e-github' ||
      url.searchParams.get('code_challenge_method') !== 'S256'
    ) {
      res.writeHead(400).end('invalid authorization')
      return
    }
    const target = new URL(redirect)
    if (
      target.origin !== 'http://auth.groupher.localhost:3104' ||
      target.pathname !== '/api/auth/callback/github'
    ) {
      res.writeHead(400).end('invalid callback')
      return
    }
    const code = randomBytes(24).toString('base64url')
    oauthCodes.set(code, { challenge, redirect })
    target.searchParams.set('code', code)
    const state = url.searchParams.get('state')
    if (state) target.searchParams.set('state', state)
    res.writeHead(302, { location: target.toString(), 'cache-control': 'no-store' }).end()
    return
  }
  if (AUTH_E2E_ENABLED && req.method === 'POST' && req.url === '/mock-oauth/token') {
    let body = ''
    req.on('data', (chunk) => {
      body += chunk
    })
    req.on('end', () => {
      const data = new URLSearchParams(body)
      const item = oauthCodes.get(data.get('code'))
      oauthCodes.delete(data.get('code'))
      if (
        !item ||
        !(
          (data.get('client_id') === 'e2e-github' &&
            data.get('client_secret') === 'e2e-github-secret') ||
          req.headers.authorization ===
            `Basic ${Buffer.from('e2e-github:e2e-github-secret').toString('base64')}`
        ) ||
        data.get('redirect_uri') !== item.redirect ||
        createHash('sha256')
          .update(data.get('code_verifier') || '')
          .digest('base64url') !== item.challenge
      ) {
        res
          .writeHead(400, { 'content-type': 'application/json' })
          .end(JSON.stringify({ error: 'invalid_grant' }))
        return
      }
      res
        .writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' })
        .end(JSON.stringify({ access_token: 'e2e-oauth-access', token_type: 'bearer' }))
    })
    return
  }
  if (AUTH_E2E_ENABLED && req.method === 'GET' && req.url === '/mock-oauth/user') {
    if (req.headers.authorization !== 'Bearer e2e-oauth-access') return res.writeHead(401).end()
    res.writeHead(200, { 'content-type': 'application/json' }).end(
      JSON.stringify({
        id: 12345,
        login: 'e2e_taken',
        name: 'E2E User',
        email: 'e2e@example.test',
      }),
    )
    return
  }

  const requestPath = req.url?.split('?')[0]
  if (req.url && (requestPath === GRAPHQL_PATH || requestPath === '/graphql')) {
    const url = new URL(req.url, `http://${req.headers.host ?? `localhost:${PORT}`}`)

    // Browser open "http://.../graphql" will be a GET without query.
    // Provide a real GraphiQL UI instead of "Missing query".
    if (req.method === 'GET' && !url.searchParams.get('query')) {
      res.statusCode = 200
      res.setHeader('content-type', 'text/html; charset=utf-8')
      res.end(renderGraphiQL(GRAPHQL_PATH))
      return
    }

    if (AUTH_E2E_ENABLED && req.method === 'POST') {
      const trusted = req.headers.authorization === 'Bearer e2e-service-token'
      if (!trusted) {
        const code = recordProtectedRequest(req.headers.cookie)
        // Community SSR is intentionally public when the access cookie is gone.
        // Browser GraphQL calls still carry the CSRF header and remain protected.
        const isBrowserGraphQL = req.headers['x-groupher-csrf'] === '1'
        if (code && (isBrowserGraphQL || hasAccessCookie(req.headers.cookie))) {
          res.statusCode = 200
          res.setHeader('content-type', 'application/json; charset=utf-8')
          res.end(JSON.stringify({ errors: [{ extensions: { code }, message: code }] }))
          return
        }
      }
    }

    handler(req, res)
    return
  }

  if (AUTH_E2E_ENABLED && req.method === 'POST' && req.url === '/oauth2/token') {
    res.statusCode = 200
    res.setHeader('cache-control', 'no-store')
    res.setHeader('content-type', 'application/json; charset=utf-8')
    res.end(
      JSON.stringify({
        access_token: 'e2e-service-token',
        expires_in: 600,
        scope:
          'auth:session:signin auth:session:read auth:session:refresh auth:session:revoke auth:oauth:read auth:oauth:flow auth:oauth:register auth:oauth:unlink',
        token_type: 'Bearer',
      }),
    )
    return
  }

  if (req.method === 'GET' && req.url === '/') {
    res.statusCode = 200
    res.setHeader('content-type', 'text/plain; charset=utf-8')
    res.end(
      [
        'Groupher GraphQL mock server',
        '',
        `- schema: ${schemaPath}`,
        `- graphql endpoint: http://localhost:${PORT}${GRAPHQL_PATH}`,
        `- health: http://localhost:${PORT}/health`,
      ].join('\n'),
    )
    return
  }

  res.statusCode = 404
  res.setHeader('content-type', 'text/plain; charset=utf-8')
  res.end('Not Found')
}).listen(PORT, () => {
  console.log(`Mock GraphQL server listening on http://localhost:${PORT}${GRAPHQL_PATH}`)
})
