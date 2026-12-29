const assert = require('node:assert/strict')
const { fork } = require('node:child_process')
const { appendFileSync, writeFileSync } = require('node:fs')
const phaseStarted = performance.now()
let cancelResources
function phase(name) {
  if (process.env.MCP_E2E_PHASE_LOG)
    appendFileSync(
      process.env.MCP_E2E_PHASE_LOG,
      JSON.stringify({
        pid: process.pid,
        phase: name,
        elapsed_ms: Math.round(performance.now() - phaseStarted),
        at: new Date().toISOString(),
      }) + '\n',
      { mode: 0o600 },
    )
}
if (process.env.MCP_E2E_PARENT_WATCH === 'true') {
  process.stdin.on('end', () => {
    phase('parent_closed')
    setTimeout(() => process.exit(1), 3000).unref()
    Promise.resolve(cancelResources?.()).finally(() => process.exit(1))
  })
  process.stdin.resume()
  process.stdin.unref?.()
}
const { EventEmitter, once } = require('node:events')
const { createHash, randomBytes } = require('node:crypto')
const { build } = require('esbuild')
const { Miniflare, convertV4MiniflareOptions } = require('miniflare')
const origin = 'https://mcp.groupher.localhost'
const resource = origin + '/'
async function verifyStdio(endpoint, cookie, community, login) {
  const { Client } = await import('@modelcontextprotocol/sdk/client/index.js')
  const { StdioClientTransport } = await import('@modelcontextprotocol/sdk/client/stdio.js')
  const result = await fetch(endpoint + '/graphql', {
    method: 'POST',
    headers: {
      Cookie: cookie,
      Origin: origin,
      'X-Groupher-CSRF': '1',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      query: `mutation ($expires:DateTime!, $grants:[CredentialGrantInput!]!) {
        createCredential(mode:MCP, name:"stdio", expiresAt:$expires, grants:$grants) {
          credential {type canRotate} token
        }
      }`,
      variables: {
        expires: new Date(Date.now() + 3600000).toISOString(),
        grants: [{ community, permissions: JSON.stringify({ 'analysis.web.read': true }) }],
      },
    }),
  })
  const { credential, token } = (await result.json()).data.createCredential
  assert.deepEqual(credential, { type: 'MANUAL', canRotate: true })
  const client = new Client({ name: 'local-stdio', version: '1' })
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: ['src/index.ts'],
    env: { GROUPHER_ENDPOINT: endpoint, GROUPHER_MCP_TOKEN: token },
  })
  try {
    await client.connect(transport)
    const { tools } = await client.listTools()
    assert.equal(tools.length, 10)
    for (const { name } of tools) {
      const args = ['session_state', 'authorized_communities'].includes(name) ? {} : { community, selection: name === 'analysis_active_visitors' ? 'visitors' : 'status' }
      if (name === 'session_state') args.selection = 'user { login }'
      if (name === 'analysis_trend_pages') args.dimension = 'PATH'
      if (name === 'analysis_trend_location') args.dimension = 'COUNTRY'
      if (name === 'analysis_trend_environment') args.dimension = 'BROWSER'
      if (name === 'analysis_trend_sources') args.dimension = 'DOMAIN'
      const reply = await client.callTool({ name, arguments: args })
      assert.notEqual(reply.isError, true, name)
      const data = JSON.parse(reply.content[0].text)
      if (name === 'session_state') assert.equal(data.sessionState.user.login, login)
      else if (name === 'authorized_communities') assert(Array.isArray(data.authorizedCommunities))
      else if (name !== 'analysis_active_visitors') assert.equal(typeof Object.values(data)[0].status, 'string')
    }
  } finally {
    await client.close()
  }
}

async function main() {
  phase('main_started')
  const { SignJWT, decodeJwt, importJWK, exportJWK, generateKeyPair, jwtVerify } =
    await import('jose')
  const { issueServiceToken } = await import('../../auth/src/service-auth.ts')
  const real = process.env.MCP_E2E_PHOENIX
  const benchmark = process.env.MCP_E2E_BENCHMARK
  const discoveryExperiment = process.env.MCP_E2E_DISCOVERY
  const testFeedback = !real || process.env.MCP_E2E_FEEDBACK === 'true'
  const sessionCookie = process.env.MCP_E2E_SESSION || 'test-user=alice'
  const viewer = process.env.MCP_E2E_SUBJECT || 'A'.repeat(43)
  const community = process.env.MCP_E2E_COMMUNITY || 'home'
  const expectedLogin = process.env.MCP_E2E_LOGIN || 'alice'
  const signer =
    real && process.env.MCP_E2E_SIGNER
      ? null
      : await generateKeyPair('RS256', { extractable: true })
  phase('signer_ready')
  const proof = await generateKeyPair('ES256', { extractable: true })
  const phoenix = 'https://phoenix.test/mcp/graphql'
  const monitor = 'https://phoenix.test/internal/monitor/mcp-calls'
  const feedbackEndpoint = new URL('/internal/monitor/mcp-feedbacks', monitor).href
  const authEnvironment = {
    SERVICE_AUTH_ISSUER: 'https://auth.test',
    SERVICE_AUTH_SIGNING_JWK: JSON.stringify({
      ...(process.env.MCP_E2E_SIGNER
        ? JSON.parse(process.env.MCP_E2E_SIGNER)
        : await exportJWK(signer.privateKey)),
      kid: 'local',
    }),
    SERVICE_AUTH_RESOURCES_JSON: JSON.stringify({
      [phoenix]: 'phoenix:mcp-graphql',
      [monitor]: 'phoenix:mcp-monitor',
    }),
    SERVICE_AUTH_CLIENTS_JSON: JSON.stringify([
      {
        clientId: 'mcp-local',
        clientRef: 'mcp-local',
        serviceName: 'mcp',
        status: 'active',
        allowedAudiences: ['phoenix:mcp-graphql', 'phoenix:mcp-monitor'],
        allowedScopes: ['mcp:query', 'mcp:lifecycle', 'mcp:issue', 'mcp:observe'],
        credentialHashes: [createHash('sha256').update('mcp-local-fixture-secret').digest('hex')],
      },
    ]),
    MCP_OAUTH_PROOF_ISSUER: origin,
    MCP_OAUTH_PROOF_JWK: JSON.stringify(await exportJWK(proof.publicKey)),
  }

  let authOrigin
  const authRequestIds = new Set()
  const phoenixRequestIds = new Set()
  let cancelledIssuances = 0
  let issuedCredential
  let lastDelegatedRequest
  let exchanges = 0
  let unavailableAuth = false
  let throttleExchange = false
  let failLifecycle = false
  let invalidProof
  let beforeLifecycleCheck
  const observedCalls = new EventEmitter()
  const feedbackSubjects = new Map()
  const submittedFeedback = new Set()
  let feedbackUnavailable = false
  let feedbackWrites = 0
  let overviewGate
  let failMonitorDelivery = false
  const outbound = async (request) => {
    if (request.url === 'https://fixture.test/lifecycle') {
      await beforeLifecycleCheck?.()
      return new Response(null, { status: 204 })
    }
    if (request.url === 'https://auth.test/oauth2/token') {
      const form = await request.clone().formData()
      if (form.get('resource') === monitor) {
        assert.equal(form.get('scope'), 'mcp:observe')
        if (authOrigin) {
          return fetch(authOrigin + '/oauth2/token', {
            method: 'POST',
            headers: {
              Authorization: request.headers.get('Authorization'),
              'Content-Type': request.headers.get('Content-Type'),
            },
            body: await request.text(),
          })
        }
        const reply = await issueServiceToken(request, authEnvironment)
        return Response.json(reply, { status: 'error' in reply ? reply.status : 200 })
      }
      exchanges++
      if (unavailableAuth) return new Response(null, { status: 503 })
      if (throttleExchange)
        return new Response(null, { status: 429, headers: { 'Retry-After': '60' } })
      if (authOrigin) {
        const requestId = request.headers.get('x-groupher-mcp-request-id')
        assert.match(requestId, /^[a-f0-9-]{36}$/)
        const response = await fetch(authOrigin + '/oauth2/token', {
          method: request.method,
          headers: {
            Authorization: request.headers.get('authorization'),
            'Content-Type': request.headers.get('content-type'),
            'X-Groupher-MCP-Request-ID': request.headers.get('x-groupher-mcp-request-id') || '',
          },
          body: await request.text(),
        })
        if (response.ok) authRequestIds.add(requestId)
        return response
      }
      const reply = await issueServiceToken(request, authEnvironment)
      return Response.json(reply, { status: 'error' in reply ? reply.status : 200 })
    }
    if (request.url === monitor || request.url === feedbackEndpoint) {
      const input = await request.json()
      if (real) {
        if (
          request.url === monitor &&
          input.tool === 'analysis_trends_overview' &&
          input.intent === 'compare' &&
          overviewGate
        ) {
          await overviewGate.promise
        }
        const response = await fetch(real + new URL(request.url).pathname, {
          method: 'POST',
          headers: {
            Authorization: request.headers.get('Authorization'),
            'Content-Type': 'application/json',
          },
          body: JSON.stringify(input),
        })
        if (request.url === monitor) observedCalls.emit(input.tool, input, response.status)
        else feedbackWrites++
        return response
      }
      const token = (request.headers.get('Authorization') || '').slice(7)
      const { payload } = await jwtVerify(token, signer.publicKey, {
        audience: 'phoenix:mcp-monitor',
        issuer: 'https://auth.test',
        subject: 'service:mcp',
      })
      assert.equal(payload.scope, 'mcp:observe')
      assert.equal(payload.mcp_delegation, undefined)
      if (request.url === feedbackEndpoint) {
        feedbackWrites++
        assert.deepEqual(Object.keys(input).sort(), ['call_id', 'category', 'feedback_subject'])
        assert.equal(input.category, 'missing_capability')
        const subject = feedbackSubjects.get(input.call_id)
        if (feedbackUnavailable || !subject) return new Response(null, { status: 409 })
        if (subject !== input.feedback_subject) return new Response(null, { status: 404 })
        const status = submittedFeedback.has(input.call_id) ? 200 : 201
        submittedFeedback.add(input.call_id)
        return new Response(null, { status })
      }
      const rejectDelivery = failMonitorDelivery && input.tool === 'analysis_trend_pages'
      if (!rejectDelivery && input.feedback_subject)
        feedbackSubjects.set(input.call_id, input.feedback_subject)
      observedCalls.emit(input.tool, input, rejectDelivery ? 503 : 201)
      return new Response(null, { status: rejectDelivery ? 503 : 201 })
    }
    if (real) {
      const path = new URL(request.url).pathname
      assert.ok(
        ['/graphql', '/mcp/graphql', '/mcp/authorization', '/mcp/authorization/issue'].includes(
          path,
        ),
      )
      if (path === '/mcp/authorization') {
        if (invalidProof) {
          const claims = decodeJwt(request.headers.get('Authorization').slice(7))
          if (invalidProof === 'expired') {
            claims.exp = Math.floor(Date.now() / 1000) - 60
            claims.iat = claims.exp - 20
          }
          if (invalidProof === 'scope') claims.scope = 'mcp:query'
          const key = await importJWK(JSON.parse(authEnvironment.SERVICE_AUTH_SIGNING_JWK), 'RS256')
          const jwt = await new SignJWT(claims)
            .setProtectedHeader({
              alg: 'RS256',
              typ: 'service_access+jwt',
              kid: invalidProof === 'unknown-key' ? 'unavailable' : 'local',
            })
            .sign(key)
          const headers = new Headers(request.headers)
          headers.set('Authorization', 'Bearer ' + jwt)
          request = new Request(request, { headers })
        }
        if (failLifecycle) return new Response(null, { status: failLifecycle })
        if (request.method === 'POST' && beforeLifecycleCheck) await beforeLifecycleCheck()
      }
      if (path === '/mcp/graphql') {
        const requestId = request.headers.get('x-groupher-mcp-request-id')
        assert.ok(authRequestIds.has(requestId), 'Phoenix received the same ID as Auth')
        phoenixRequestIds.add(requestId)
        const claims = JSON.parse(
          Buffer.from(request.headers.get('Authorization').split('.')[1], 'base64url'),
        )
        issuedCredential = claims.mcp_delegation.credential_id
        lastDelegatedRequest = { request: request.clone(), claims }
      }
      const headers = new Headers(request.headers)
      headers.delete('host')
      headers.delete('content-length')
      if (path.endsWith('/issue')) {
        const swapped = new Headers(headers)
        swapped.set(
          'Cookie',
          headers.get('Cookie') === sessionCookie
            ? process.env.MCP_E2E_SECOND_SESSION
            : sessionCookie,
        )
        assert.equal((await fetch(real + path, { method: 'POST', headers: swapped })).status, 403)
        assert.equal(
          (await fetch(real + path, { method: 'POST', headers: { Cookie: sessionCookie } })).status,
          401,
        )
        assert.equal(
          (
            await fetch(real + path, {
              method: 'POST',
              headers: { Authorization: headers.get('Authorization') },
            })
          ).status,
          401,
        )
      }
      // Bun decodes compressed replies before handing them to the Miniflare bridge.
      if (path === '/mcp/graphql') headers.set('accept-encoding', 'identity')
      const response = await fetch(real + path, {
        method: request.method,
        headers,
        body: request.method === 'DELETE' ? undefined : await request.text(),
        redirect: 'manual',
      })
      if (path === '/mcp/authorization' && request.method === 'DELETE') {
        assert.equal(response.status, 204)
        cancelledIssuances++
      }
      if (path.endsWith('/issue') && response.ok) {
        assert.deepEqual(Object.keys(await response.clone().json()), ['id'])
        const duplicate = await fetch(real + path, { method: 'POST', headers })
        assert.equal(duplicate.status, 403)
      }
      return response
    }
    assert.equal(request.url, phoenix)
    const token = (request.headers.get('Authorization') || '').slice(7)
    const { payload } = await jwtVerify(token, signer.publicKey, {
      audience: 'phoenix:mcp-graphql',
      issuer: 'https://auth.test',
      subject: 'service:mcp',
    })
    const { query } = await request.json()
    const { user_subject } = payload.mcp_delegation
    const login = user_subject === 'A'.repeat(43) ? 'alice' : 'bob'
    return Response.json({
      data: query.includes('authorizedCommunities') ? {authorizedCommunities: [{capabilities: ['analysis.web.read']}]} : query.includes('sessionState')
        ? { sessionState: { isValid: true, user: { login } } }
        : {
            analysisTrendsOverview: {
              status: 'ok', provider: 'umami', summary: null, range: null, chart: null,
            },
          },
    })
  }
  const result = await build({
    entryPoints: ['test/oauth-worker.ts'],
    bundle: true,
    loader: { ".graphql": "text" },
    write: false,
    format: 'esm',
    external: ['cloudflare:workers'],
  })
  const edgeBundle = await build({
    entryPoints: ['../../infra/edge-router/src/index.ts'],
    bundle: true,
    loader: { ".graphql": "text" },
    write: false,
    format: 'esm',
  })
  phase('bundles_ready')
  const mf = new Miniflare(
    convertV4MiniflareOptions({
      workers: [
        {
          name: 'mcp',
          modules: [
            {
              type: 'ESModule',
              path: 'worker.mjs',
              contents:
                result.outputFiles[0].text +
                (process.env.MCP_E2E_STARTUP_FAILURE === 'true'
                  ? '\nthrow new Error("Controlled OAuth startup failure")'
                  : ''),
            },
          ],
          compatibilityDate: '2026-11-25',
          kvNamespaces: ['OAUTH_KV'],
          durableObjects: { MCP_TOKENS: { className: 'McpTokens', useSQLite: true } },
          bindings: {
            PROOF_KEY: JSON.stringify(await exportJWK(proof.privateKey)),
            REAL_PHOENIX: Boolean(real),
            FEEDBACK_ENABLED: testFeedback,
            DISCOVERY_EXPERIMENT: discoveryExperiment ?? '',
            ENTRY_LIMIT: benchmark ? '120' : '5',
          },
          outboundService: outbound,
        },
        {
          name: 'edge',
          modules: [
            { type: 'ESModule', path: 'edge.mjs', contents: edgeBundle.outputFiles[0].text },
          ],
          compatibilityDate: '2026-11-25',
          serviceBindings: { MCP: 'mcp' },
          bindings: {
            MCP_RESOURCE: resource,
            MCP_ACCESS: 'public',
            CUSTOM_DOMAIN_COMMUNITIES: '{}',
            NODE_ENV: 'test',
          },
        },
      ],
    }),
  )
  let authProcess
  const startup = performance.now()
  let cleanupPromise
  const closeResources = () =>
    (cleanupPromise ??= (async () => {
      overviewGate?.release()
      try {
        await mf.dispose()
      } finally {
        if (authProcess?.connected) {
          const closed = once(authProcess, 'exit')
          authProcess.disconnect()
          await closed
        }
      }
      phase('resources_closed')
    })())
  cancelResources = closeResources
  try {
    phase('runtime_starting')
    const edge = await mf.getWorker('edge')
    phase('runtime_ready')
    console.log(`OAuth fixture runtime ready in ${Math.round(performance.now() - startup)}ms`)
    const call = (path, init) => {
      const options = { redirect: 'manual', ...init }
      return path.startsWith('/fixture/')
        ? mf.dispatchFetch(origin + path, options)
        : edge.fetch(origin + path, options)
    }
    if (real) {
      authProcess = fork('../auth/src/e2e/mcp-service-auth.ts', [], {
        execArgv: [],
        env: { ...process.env, ...authEnvironment },
      })
      const [{ port }] = await Promise.race([
        once(authProcess, 'message', { signal: AbortSignal.timeout(5000) }),
        once(authProcess, 'exit', { signal: AbortSignal.timeout(5000) }).then(([code]) => {
          throw new Error(`Auth fixture exited before listening: ${code}`)
        }),
      ])
      authOrigin = `http://127.0.0.1:${port}`
      assert.equal((await fetch(authOrigin + '/.well-known/jwks.json')).status, 200)
      phase('independent_auth_ready')
    }
    const localWorker = await call('/fixture/local-worker/.well-known/oauth-protected-resource')
    assert.equal(localWorker.status, 200)
    assert.equal((await localWorker.json()).resource, resource)
    const registerLocal = (redirectUri, token) =>
      call('/fixture/local-worker/_local/mcp/clients', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: JSON.stringify({ name: 'Local CLI', redirectUri }),
      })
    assert.equal((await registerLocal('http://127.0.0.1:8610/callback', 'wrong')).status, 404)
    assert.equal(
      (await registerLocal('https://other.example/callback', 'local-registration-fixture')).status,
      400,
    )
    const client = await registerLocal(
      'http://127.0.0.1:8610/callback',
      'local-registration-fixture',
    )
    assert.equal(client.status, 201)
    assert.ok((await client.json()).clientId)
    const app = await (await call('/fixture/register')).json()
    assert.ok(app.clientId)
    phase('client_registered')
    const { discoverOAuthProtectedResourceMetadata, extractResourceMetadataUrl } =
      await import('@modelcontextprotocol/sdk/client/auth.js')
    const challenge = await call('/', { method: 'POST' })
    assert.equal(challenge.status, 401)
    assert.equal((await call('/mcp', { method: 'POST' })).status, 404)
    assert.equal(
      (await call('/', { method: 'POST', headers: { Authorization: 'Bearer invalid' } })).status,
      401,
    )
    assert.equal(
      (await call('/', { method: 'POST', headers: { Origin: 'https://other.example' } })).status,
      403,
    )
    const discovered = await discoverOAuthProtectedResourceMetadata(
      new URL(resource),
      {
        resourceMetadataUrl: extractResourceMetadataUrl(challenge),
      },
      (input, init) => mf.dispatchFetch(input.toString(), init),
    )
    assert.equal(discovered.resource, resource)
    assert.deepEqual(discovered.authorization_servers, [origin])
    const protectedMetadata = await call('/.well-known/oauth-protected-resource')
    assert.equal((await protectedMetadata.json()).resource, resource)
    assert.equal(protectedMetadata.headers.get('cache-control'), 'no-store')
    assert.match(protectedMetadata.headers.get('x-request-id'), /^[a-f0-9-]{36}$/)
    const serverMetadata = await (await call('/.well-known/oauth-authorization-server')).json()
    assert.equal(serverMetadata.issuer, origin)
    const tokenPath = new URL(serverMetadata.token_endpoint).pathname
    const revokePath = new URL(serverMetadata.revocation_endpoint).pathname
    const tokenForm = (path, fields) =>
      call(path, {
        method: 'POST',
        body: new URLSearchParams({ client_id: app.clientId, ...fields }),
      })
    const refresh = (token, target = resource) =>
      tokenForm(tokenPath, {
        grant_type: 'refresh_token',
        refresh_token: token,
        resource: target,
      })
    const requestWith = (accessToken) => (method, params) =>
      call('/', {
        method: 'POST',
        headers: {
          authorization: 'Bearer ' + accessToken,
          'content-type': 'application/json',
          accept: 'application/json, text/event-stream',
        },
        body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
      })
    const authorize = async (
      browserCookie,
      subject,
      selectedCommunity,
      expectBlocked = false,
      failStorage = false,
      failGrant = false,
    ) => {
      phase('authorization_started')
      const verifier = randomBytes(32).toString('base64url')
      const challenge = createHash('sha256').update(verifier).digest('base64url')
      const authParams = new URLSearchParams({
        response_type: 'code',
        client_id: app.clientId,
        redirect_uri: app.redirectUris[0],
        scope: 'mcp:read',
        state: 'local-state',
        resource,
        code_challenge: challenge,
        code_challenge_method: 'S256',
      })
      if (!real) {
        for (const key of ['state', 'resource']) {
          const invalid = new URLSearchParams(authParams)
          invalid.delete(key)
          assert.equal((await call('/authorize?' + invalid)).status, 400)
          assert.equal((await call('/authorize?' + authParams + '&' + key + '=again')).status, 400)
        }
      }
      if (!real) {
        const dynamic = new URLSearchParams(authParams)
        dynamic.set('redirect_uri', 'http://127.0.0.1:8611/callback')
        assert.equal(
          (await call('/authorize?' + dynamic, { headers: { cookie: browserCookie } })).status,
          200,
        )
      }
      const wrongRedirect = new URLSearchParams(authParams)
      wrongRedirect.set('redirect_uri', 'https://unexpected.example/callback')
      const rejected = await call('/authorize?' + wrongRedirect, {
        headers: { cookie: browserCookie },
      })
      assert.equal(rejected.status, 400)
      assert.equal(rejected.headers.get('location'), null)
      const readCookies = (response) =>
        response.headers
          .getSetCookie()
          .map((value) => value.split(';')[0])
          .join('; ')
      const beginLogin = async () => {
        const anonymous = await call(
          '/authorize?' + authParams + '&callbackUrl=https%3A%2F%2Felsewhere.example',
        )
        assert.equal(anonymous.status, 303)
        const login = new URL(anonymous.headers.get('location'))
        assert.equal(login.href.split('?')[0], 'https://auth.groupher.localhost/api/auth/signin')
        const callback = new URL(login.searchParams.get('callbackUrl'))
        assert.equal(callback.origin, origin)
        assert.equal(callback.pathname, '/authorize/resume')
        assert.deepEqual([...callback.searchParams.keys()], ['state'])
        return { resume: callback.pathname + callback.search, cookies: readCookies(anonymous) }
      }
      const canceled = await beginLogin()
      const denied = await call(canceled.resume, { headers: { Cookie: canceled.cookies } })
      assert.equal(denied.status, 303)
      const canceledCallback = new URL(denied.headers.get('Location'))
      assert.equal(canceledCallback.searchParams.get('error'), 'access_denied')
      assert.equal(canceledCallback.searchParams.get('state'), 'local-state')

      const pending = await beginLogin()
      assert.equal((await call(pending.resume, { headers: { Cookie: browserCookie } })).status, 400)
      const signedIn = { headers: { Cookie: browserCookie + '; ' + pending.cookies } }
      const auth = await call(pending.resume, signedIn)
      const page = await auth.text()
      assert.equal((await call(pending.resume, signedIn)).status, 400)

      const existing = await call('/authorize?' + authParams, {
        headers: { Cookie: browserCookie },
      })
      assert.equal(existing.status, 200)
      await existing.body?.cancel()
      assert.equal(auth.status, 200, page)
      assert.match(page, /当前账号 @/)
      if (!expectBlocked) assert.match(page, /断开客户端不会撤销业务授权/)
      assert.match(auth.headers.get('Content-Security-Policy'), /style-src 'nonce-/)
      assert.equal(auth.headers.get('Referrer-Policy'), 'origin')
      const handle = /name="handle" value="([^"]+)"/.exec(page)[1]
      const cookie = auth.headers
        .getSetCookie()
        .map((value) => value.split(';')[0])
        .join('; ')
      const swappedCookie = process.env.MCP_E2E_SECOND_SESSION
      if (swappedCookie && browserCookie === sessionCookie) {
        const swapped = await call('/authorize', {
          method: 'POST',
          headers: { origin, cookie: swappedCookie + '; ' + cookie },
          body: new URLSearchParams({
            handle,
            viewer: subject,
            community: selectedCommunity,
            decision: 'allow',
          }),
        })
        assert.equal(swapped.status, 403)
      }
      const submit = (decision) =>
        call('/authorize', {
          method: 'POST',
          headers: {
            origin,
            cookie: browserCookie + '; ' + cookie,
            ...(failGrant ? { 'X-Fixture-Fail-Grant': 'yes' } : {}),
          },
          body: new URLSearchParams({
            handle,
            viewer: subject,
            community: selectedCommunity,
            decision,
          }),
        })
      if (expectBlocked) {
        assert.match(page, /当前账号没有可授权的社区/)
        assert.doesNotMatch(page, /name="decision" value="allow"/)
        const invalidApproval = await submit('allow')
        assert.equal(invalidApproval.status, 403)
        assert.match(await invalidApproval.text(), /连接 MCP 需要至少管理一个社区/)
        const canceled = await submit('deny')
        assert.equal(canceled.status, 303)
        assert.equal(
          new URL(canceled.headers.get('Location')).searchParams.get('error'),
          'access_denied',
        )
        return
      }
      assert.match(page, /name="decision" value="allow"/)
      assert.match(page, /type="radio" name="community" value="" required/)
      assert.doesNotMatch(page, /<input[^>]+checked/)
      assert.match(page, /value="deny" formnovalidate/)
      const consent = await submit('allow')
      if (failGrant) {
        assert.equal(consent.status, 503)
        assert.equal(consent.headers.get('Location'), null)
        return
      }
      assert.equal(consent.status, 303, await consent.clone().text())
      const done = new URL(consent.headers.get('location'))
      assert.equal(done.searchParams.get('state'), 'local-state')
      const tokenRequest = (code_verifier, target = resource) =>
        call(tokenPath, {
          headers: failStorage ? { 'X-Fixture-Fail-Second-Write': 'yes' } : {},
          method: 'POST',
          body: new URLSearchParams({
            grant_type: 'authorization_code',
            client_id: app.clientId,
            redirect_uri: app.redirectUris[0],
            code: done.searchParams.get('code'),
            code_verifier,
            resource: target,
          }),
        })
      assert.equal((await tokenRequest('bad_verifier_'.repeat(5))).status, 400)
      assert.equal((await tokenRequest(verifier, 'https://elsewhere.example/mcp')).status, 400)
      assert.equal((await tokenRequest(verifier, origin + '/mcp')).status, 400)
      const token = await tokenRequest(verifier)
      if (failStorage) {
        assert.equal(token.status, 503)
        assert.equal((await token.json()).error, 'temporarily_unavailable')
        failStorage = false
        const retry = await tokenRequest(verifier)
        assert.equal(retry.status, 400)
        assert.equal((await retry.json()).error, 'invalid_grant')
        return
      }
      assert.equal(token.status, 200, await token.clone().text())
      const tokens = await token.json()
      return {
        ...tokens,
        request: requestWith(tokens.access_token),
        replay: () => tokenRequest(verifier),
      }
    }
    if (!real) {
      await authorize('test-user=bob', 'B'.repeat(43), '', true)
    }
    const {
      request,
      replay,
      refresh_token: firstRefresh,
    } = await authorize(sessionCookie, viewer, community)
    const beforeDiscovery = exchanges
    const listResponse = await request('tools/list')
    assert.equal(listResponse.status, 200, await listResponse.clone().text())
    const list = await listResponse.json()
    if (benchmark) {
      const samples = []
      for (let repetition = 0; repetition < 5; repetition++) {
        for (const scenario of ['overview', 'sources', 'unauthorized']) {
          for (const session of ['cold', 'repeat']) {
            const start = performance.now()
            const exchangesBefore = exchanges
            const queriesBefore = phoenixRequestIds.size
            const payloads = []
            let discoveryCalls = 0
            let businessCalls = 0
            if (session === 'cold') {
              const listing = await request('tools/list')
              assert.equal(listing.status, 200)
              payloads.push((await listing.json()).result)
            }
            const slug = scenario === 'unauthorized' ? 'unmatched-community' : community
            const tool = async (name, args) => {
              const response = await request('tools/call', { name, arguments: { community: slug, ...args } })
              assert.equal(response.status, 200)
              const result = (await response.json()).result
              payloads.push(result)
              if (name === 'find_queries') discoveryCalls++
              else businessCalls++
              return result
            }
            if (scenario === 'overview') {
              assert(!(await tool('analysis_trends_overview', { days: 7 })).isError)
            } else if (benchmark === 'A') {
              const result = await tool('analysis_trend_sources', { days: 7, dimension: 'CHANNEL' })
              assert.equal(Boolean(result.isError), scenario === 'unauthorized')
              if (!result.isError) assert.match(result.content[0].text, /analysisTrendSources/)
            } else {
              const found = await tool('find_queries', { query: '流量来源' })
              assert.equal(Boolean(found.isError), scenario === 'unauthorized')
              if (!found.isError) {
                assert.match(found.content[0].text, /analysis_trend_sources/)
                if (benchmark === 'C') {
                  const detail = await tool('find_queries', { name: 'analysis_trend_sources', detail: 'full' })
                  assert(!detail.isError)
                  assert.match(detail.content[0].text, /inputSchema/)
                }
                const result = await tool('run_query', {
                  name: 'analysis_trend_sources', input: { days: 7, dimension: 'CHANNEL' },
                })
                assert(!result.isError)
                assert.match(result.content[0].text, /analysisTrendSources/)
              }
            }
            samples.push({
              benchmark, scenario, session, payloads, discoveryCalls, businessCalls,
              authExchanges: exchanges - exchangesBefore, phoenixCalls: phoenixRequestIds.size - queriesBefore,
              elapsedMs: performance.now() - start,
            })
          }
        }
      }
      if (process.env.MCP_E2E_BENCHMARK_OUTPUT) {
        writeFileSync(process.env.MCP_E2E_BENCHMARK_OUTPUT, JSON.stringify({ benchmark, samples }))
      }
      console.log('Hosted SDK benchmark passed')
      return
    }
    if (discoveryExperiment) {
      const names = list.result.tools.map(({ name }) => name)
      assert(names.includes('find_queries') && names.includes('run_query'))
      assert(!names.includes('analysis_trend_sources'))
      assert.equal(exchanges, beforeDiscovery + 1)
      const find = { name: 'find_queries', arguments: { community, query: '流量来源' } }
      const run = {
        name: 'run_query',
        arguments: { community, name: 'analysis_trend_sources', input: { dimension: 'CHANNEL' } },
      }
      const invoke = async (params, recordName) => {
        const record = once(observedCalls, recordName, { signal: AbortSignal.timeout(5000) })
        const response = await request('tools/call', params)
        const result = (await response.json()).result
        const [call, status] = await record
        assert.equal(response.status, 200)
        assert.equal(status, 204)
        assert.equal(call.entry_tool, params.name)
        assert(!JSON.stringify(call).includes('流量来源'))
        return { result, call }
      }

      const found = await invoke(find, 'find_queries')
      assert(!found.result.isError)
      assert.match(found.result.content[0].text, /analysis_trend_sources/)
      assert.equal(found.call.operation, 'McpCommunityCapabilities')
      assert.equal(found.call.result, 'success')
      assert.equal(exchanges, beforeDiscovery + 2)

      const executed = await invoke(run, 'analysis_trend_sources')
      assert(!executed.result.isError)
      assert.equal(executed.call.operation, 'McpAnalysisTrendSources')
      assert.equal(executed.call.exposure, 'discoverable')
      assert.equal(executed.call.result, 'success')
      assert.notEqual(executed.call.call_id, found.call.call_id)
      assert.equal(exchanges, beforeDiscovery + 3)

      const phoenixCount = phoenixRequestIds.size
      throttleExchange = true
      const throttled = await invoke(run, 'analysis_trend_sources')
      throttleExchange = false
      assert(throttled.result.isError)
      assert.match(throttled.result.content[0].text, /Auth delegation rate limit reached/)
      assert.equal(throttled.call.error_code, 'rate_limited')
      assert.equal(phoenixRequestIds.size, phoenixCount)

      const revoked = await fetch(real + '/_mcp_test/revoke_analysis', {
        method: 'POST',
        headers: { 'X-MCP-Test-Key': process.env.MCP_E2E_FIXTURE_KEY },
      })
      assert.equal(revoked.status, 204)
      const denied = await invoke(run, 'analysis_trend_sources')
      assert(denied.result.isError)
      assert.equal(denied.call.error_code, 'permission_denied')

      const prior = exchanges
      for (const params of [find, run]) {
        const limited = await request('tools/call', params)
        assert.equal(limited.status, 429)
        assert.match(limited.headers.get('Retry-After'), /^[1-9][0-9]?$/)
      }
      assert.equal(exchanges, prior)
      assert(authOrigin && authRequestIds.size >= 3)
      console.log('Hosted discovery delegation, revocation, entry quota and Insights passed')
      return
    }
    assert.equal(list.result.tools.length, testFeedback ? 11 : 10)
    assert.equal(exchanges, beforeDiscovery + 1, 'Discovery checks current credential capabilities')
    const recordedIdentity = real
      ? once(observedCalls, 'session_state', { signal: AbortSignal.timeout(5000) })
      : null
    const identityResponse = await request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
    if (real) {
      const requestId = identityResponse.headers.get('x-request-id')
      assert.ok(phoenixRequestIds.has(requestId), 'Edge carries the same ID as Auth and Phoenix')
    }
    const identity = await identityResponse.json()
    assert.equal(JSON.parse(identity.result.content[0].text).sessionState.user.login, expectedLogin)
    if (recordedIdentity) {
      const [call, ingestStatus] = await recordedIdentity
      assert.equal(ingestStatus, 204)
      assert.equal(call.login, expectedLogin)
      assert.equal(call.community_slug, undefined)
      assert.ok(call.request_id)
      const response = await fetch(real + '/graphql', {
        method: 'POST',
        headers: {
          Cookie: sessionCookie,
          Origin: origin,
          'X-Groupher-CSRF': '1',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          query:
            'query ($id:ID!) { mcpCall(callId:$id) { callId requestId tool login communitySlug result } }',
          variables: { id: call.call_id },
        }),
      })
      assert.deepEqual((await response.json()).data?.mcpCall, {
        callId: call.call_id,
        requestId: call.request_id,
        tool: 'session_state',
        login: expectedLogin,
        communitySlug: null,
        result: 'success',
      })
      console.log('Worker Monitor ingestion and authorized Phoenix trace read passed')
    }
    if (!real) {
      failMonitorDelivery = true
      const summary = once(observedCalls, 'analysis_trend_pages', {
        signal: AbortSignal.timeout(3000),
      })
      const previousExchanges = exchanges
      const invalid = await request('tools/call', {
        name: 'analysis_trend_pages',
        arguments: { community: 'unconfirmed-community', dimension: 'REFERRER' },
      })
      assert.equal(invalid.status, 200)
      assert.equal((await invalid.json()).result.isError, true)
      const [call] = await summary
      assert.equal(call.result, 'rejected')
      assert.equal(call.error_code, 'invalid_enum')
      assert.equal(call.community_slug, undefined)
      assert.equal(call.login, undefined)
      assert.equal(exchanges, previousExchanges)
      failMonitorDelivery = false
    }
    unavailableAuth = true
    const offline = await (
      await request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
    ).json()
    assert.equal(offline.result.isError, true)
    assert.match(offline.result.content[0].text, /temporarily unavailable/)
    unavailableAuth = false
    throttleExchange = true
    const throttled = await (
      await request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
    ).json()
    throttleExchange = false
    assert.equal(throttled.result.isError, true)
    assert.match(throttled.result.content[0].text, /rate limit reached.*Retry after 60s/)
    const recordedOverview = testFeedback
      ? once(observedCalls, 'analysis_trends_overview', { signal: AbortSignal.timeout(5000) })
      : null
    if (real && testFeedback) {
      let release
      const promise = new Promise((resolve) => (release = resolve))
      overviewGate = { promise, release }
    }
    const overview = await (
      await request('tools/call', {
        name: 'analysis_trends_overview',
        arguments: testFeedback ? { community, intent: 'compare' } : { community },
      })
    ).json()
    const overviewData = JSON.parse(overview.result.content[0].text)
    assert.equal(typeof overviewData.analysisTrendsOverview.status, 'string')
    if (recordedOverview) {
      const callRef = overviewData.callRef
      const reply = async (invoke) => {
        const response = await invoke('tools/call', {
          name: 'send_feedback',
          arguments: { callRef, category: 'missing_capability' },
        })
        const { result } = await response.json()
        return JSON.parse(result.content[0].text)
      }
      if (real) {
        try {
          assert.equal(typeof callRef, 'string')
          assert.deepEqual(await reply(request), { status: 'pending', retryable: true })
        } finally {
          overviewGate.release()
          overviewGate = undefined
        }
      } else {
        feedbackUnavailable = true
        assert.deepEqual(await reply(request), { status: 'pending', retryable: true })
        feedbackUnavailable = false
      }
      const [trace, status] = await recordedOverview
      assert.equal(status, real ? 204 : 201)
      assert.equal(trace.intent, 'compare')
      assert.match(trace.feedback_subject, /^[a-f0-9]{64}$/)
      assert.equal(typeof callRef, 'string')
      assert.equal(callRef.includes(trace.call_id), false)
      assert.equal(callRef.includes(trace.feedback_subject), false)
      assert.deepEqual(await reply(request), { status: 'accepted', retryable: false })
      assert.deepEqual(await reply(request), { status: 'duplicate', retryable: false })
      if (real) {
        const fetchFeedback = (cookie) =>
          fetch(real + '/graphql', {
            method: 'POST',
            headers: {
              Cookie: cookie,
              Origin: origin,
              'X-Groupher-CSRF': '1',
              'Content-Type': 'application/json',
            },
            body: JSON.stringify({
              query: `query ($filter:McpCallFilter) {
                pagedMcpFeedback(filter:$filter) { entries { callId category tool } }
              }`,
              variables: {
                filter: { requestId: trace.request_id },
              },
            }),
          }).then((response) => response.json())
        assert.deepEqual((await fetchFeedback(sessionCookie)).data?.pagedMcpFeedback?.entries, [
          { callId: trace.call_id, category: 'missing_capability', tool: trace.tool },
        ])
        if (process.env.MCP_E2E_SECOND_SESSION) {
          const denied = await fetchFeedback(process.env.MCP_E2E_SECOND_SESSION)
          assert.ok(
            denied.errors?.length,
            'A community administrator cannot read platform feedback',
          )
        }
        console.log('Phoenix feedback pending, accepted, duplicate and authorized read passed')
      }
      const differentConsent = await authorize(sessionCookie, viewer, community)
      const writesBefore = feedbackWrites
      assert.deepEqual(await reply(differentConsent.request), {
        status: 'invalid_reference',
        retryable: false,
      })
      assert.equal(feedbackWrites, writesBefore)
      console.log(
        'Worker Agent feedback reference, managed Monitor token and duplicate validation passed',
      )
    }
    if (real) {
      for (const [suffix, field, extra] of [
        ['pages', 'analysisTrendPages', { dimension: 'PATH' }],
        ['sources', 'analysisTrendSources', { dimension: 'REFERRER' }],
        ['traffic', 'analysisTrendTraffic', {}],
      ]) {
        const response = await (
          await request('tools/call', {
            name: 'analysis_trend_' + suffix,
            arguments: { community, ...extra },
          })
        ).json()
        assert.notEqual(response.result.isError, true, response.result.content[0].text)
        assert.equal(typeof JSON.parse(response.result.content[0].text)[field]?.status, 'string')
      }
    }
    const firstCredential = issuedCredential
    if (real) await verifyStdio(real, sessionCookie, community, expectedLogin)
    await authorize(sessionCookie, viewer, '', false, true)
    const single = await authorize(sessionCookie, viewer, '')
    if (real) {
      const identityOnly = await single.request('tools/call', {
        name: 'authorized_communities', arguments: {},
      })
      const reply = (await identityOnly.json()).result
      assert(!reply.isError)
      assert.deepEqual(JSON.parse(reply.content[0].text), { authorizedCommunities: [] })
    }
    assert.equal(
      (await tokenForm(revokePath, { token: single.access_token, token_type_hint: 'access_token' }))
        .status,
      200,
    )
    assert.equal((await single.request('tools/list')).status, 401)
    assert.equal((await refresh(single.refresh_token)).status, 200)
    const replayed = await authorize(sessionCookie, viewer, '')
    assert.equal(
      (await replayed.request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })).status,
      200,
    )
    const captured = lastDelegatedRequest
    if (real) {
      failLifecycle = 503
      // Provider replay detection must work even when Phoenix is offline.
    }
    assert.equal((await replayed.replay()).status, 400)
    failLifecycle = false
    assert.equal((await replayed.request('tools/list', {})).status, 401)
    if (real) {
      assert.ok(Date.now() < captured.claims.exp * 1000)
      assert.equal((await outbound(captured.request)).status, 200)
      const listing = await fetch(real + '/graphql', {
        method: 'POST',
        headers: {
          Cookie: sessionCookie,
          Origin: origin,
          'X-Groupher-CSRF': '1',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          query:
            'query { pagedCredentials(mode: MCP, pagi: {page: 1, size: 20}) { entries { id name status type issuedAt lastUsedAt canRotate prefix } } }',
        }),
      })
      const entries = (await listing.json()).data.pagedCredentials.entries
      const row = entries.find(
        (item) => item.id === String(captured.claims.mcp_delegation.credential_id),
      )
      assert.equal(row.status, 'ACTIVE')
      assert.equal(row.type, 'OAUTH')
      assert.equal(row.canRotate, false)
      assert.equal(row.prefix, null)
      assert.equal(row.name, 'Local test')
      assert.ok(Number.isFinite(Date.parse(row.issuedAt)))
      assert.ok(Number.isFinite(Date.parse(row.lastUsedAt)))
      const rotation = await fetch(real + '/graphql', {
        method: 'POST',
        headers: {
          Cookie: sessionCookie,
          Origin: origin,
          'X-Groupher-CSRF': '1',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          query: 'mutation ($id:ID!) { rotateCredential(id:$id) { token } }',
          variables: { id: row.id },
        }),
      })
      const rejected = await rotation.json()
      assert.ok(rejected.errors?.length)
      assert.ok(!rejected.data?.rotateCredential?.token)
    }
    // Hold a valid refresh inside the Provider while the client disconnects.
    const concurrent = await authorize(sessionCookie, viewer, '')
    const entered = Promise.withResolvers()
    const release = Promise.withResolvers()
    beforeLifecycleCheck = () => {
      entered.resolve()
      return release.promise
    }
    const pending = refresh(concurrent.refresh_token)
    await Promise.race([
      entered.promise,
      pending.then(() => assert.fail('Refresh skipped lifecycle')),
    ])
    const disconnect = tokenForm(revokePath, {
      token: concurrent.refresh_token,
      token_type_hint: 'refresh_token',
    })
    try {
      await Promise.race([disconnect, new Promise((resolve) => setTimeout(resolve, 100))])
    } finally {
      beforeLifecycleCheck = undefined
      release.resolve()
    }
    const refreshedPair = await pending
    assert.equal(refreshedPair.status, 200)
    const pair = await refreshedPair.json()
    assert.equal((await disconnect).status, 200)
    assert.equal((await requestWith(pair.access_token)('tools/list')).status, 401)
    assert.equal((await refresh(pair.refresh_token)).status, 400)
    assert.equal((await refresh(concurrent.refresh_token)).status, 400)

    const lifecycle = await authorize(sessionCookie, viewer, '')
    assert.equal(
      (await refresh(lifecycle.refresh_token, 'https://elsewhere.example/mcp')).status,
      400,
    )
    const refreshed = await refresh(lifecycle.refresh_token)
    assert.equal(refreshed.status, 200, await refreshed.clone().text())
    const rotated = await refreshed.json()
    assert.notEqual(rotated.refresh_token, lifecycle.refresh_token)
    const latest = await refresh(rotated.refresh_token)
    assert.equal(latest.status, 200)
    const current = await latest.json()
    assert.equal((await refresh(lifecycle.refresh_token)).status, 400)
    assert.equal((await tokenForm(revokePath, { token: lifecycle.refresh_token })).status, 200)
    assert.equal((await requestWith(current.access_token)('tools/list', {})).status, 200)
    const afterRefresh = requestWith(rotated.access_token)
    const refreshedIdentity = await (
      await afterRefresh('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
    ).json()
    assert.equal(JSON.parse(refreshedIdentity.result.content[0].text).sessionState.user.login, expectedLogin)
    if (real) assert.notEqual(issuedCredential, firstCredential)
    const priorDelegation = lastDelegatedRequest
    const revokeForm = {
      token: rotated.refresh_token,
      token_type_hint: 'refresh_token',
    }

    if (real) {
      const rejectedControl = await outbound(
        new Request('https://phoenix.test/mcp/authorization', {
          method: 'POST',
          headers: { Authorization: priorDelegation.request.headers.get('Authorization') },
        }),
      )
      assert.equal(rejectedControl.status, 401, 'Query delegations cannot manage credentials')
      failLifecycle = 503
      assert.equal((await refresh(rotated.refresh_token)).status, 503)
      failLifecycle = 401
      assert.equal((await refresh(rotated.refresh_token)).status, 503)
      failLifecycle = false
      for (invalidProof of ['scope', 'expired', 'unknown-key']) {
        const failure = await refresh(rotated.refresh_token)
        assert.equal(failure.status, 503)
        assert.equal((await failure.json()).error, 'temporarily_unavailable')
      }
      invalidProof = undefined
      const stillUsable = await (
        await afterRefresh('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
      ).json()
      assert.notEqual(stillUsable.result.isError, true)
      failLifecycle = 503
    }

    const partial = await call(revokePath, {
      method: 'POST',
      headers: { 'X-Fixture-Fail-Cleanup': 'yes' },
      body: new URLSearchParams({ client_id: app.clientId, ...revokeForm }),
    })
    assert.equal(partial.status, 503)
    const revokedGrant = await tokenForm(revokePath, revokeForm)
    assert.equal(revokedGrant.status, 200)
    failLifecycle = false
    assert.equal((await tokenForm(revokePath, revokeForm)).status, 200)
    const beforeDenied = exchanges
    for (const invoke of [lifecycle.request, afterRefresh]) {
      const rejected = await invoke('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
      assert.equal(rejected.status, 401)
      assert.match(rejected.headers.get('WWW-Authenticate'), /invalid_token/)
    }
    assert.equal(exchanges, beforeDenied)
    for (const token of [lifecycle.refresh_token, rotated.refresh_token]) {
      const rejected = await refresh(token)
      assert.equal(rejected.status, 400)
      assert.equal((await rejected.json()).error, 'invalid_grant')
    }
    const manageCredential = async (field, credentialId, grantCommunity) => {
      const id = String(credentialId)
      const query = grantCommunity
        ? `mutation ($id: ID!, $community: String!) {
            ${field}(id: $id, community: $community) { id }
          }`
        : `mutation ($id: ID!) { ${field}(id: $id) { id } }`
      const updated = await fetch(real + '/graphql', {
        method: 'POST',
        headers: {
          Cookie: sessionCookie,
          Origin: origin,
          'X-Groupher-CSRF': '1',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          query,
          variables: { id, community: grantCommunity },
        }),
      })
      assert.equal((await updated.json()).data?.[field]?.id, id)
    }
    if (real) {
      const { claims, request: delegated } = priorDelegation
      assert.ok(claims.exp > claims.iat && claims.exp - claims.iat <= 20)
      assert.ok(Date.now() < claims.exp * 1000, 'Verify Provider revocation before JWT expiry')
      assert.equal((await outbound(delegated)).status, 200)
    }
    const secondSession = process.env.MCP_E2E_SECOND_SESSION
    let second
    if (secondSession) {
      second = await authorize(secondSession, process.env.MCP_E2E_SECOND_SUBJECT, '')
      const other = await (
        await second.request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
      ).json()
      assert.equal(JSON.parse(other.result.content[0].text).sessionState.user.login, process.env.MCP_E2E_SECOND_LOGIN)
      const restricted = await (
        await second.request('tools/call', {
          name: 'analysis_trends_overview',
          arguments: { community },
        })
      ).json()
      assert.equal(restricted.result.isError, true)
    }

    if (real) {
      const otherCommunity = process.env.MCP_E2E_OTHER_COMMUNITY
      const added = await fetch(real + '/graphql', {
        method: 'POST',
        headers: {
          Cookie: sessionCookie,
          Origin: origin,
          'X-Groupher-CSRF': '1',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          query:
            'mutation ($id: ID!, $community: String!, $permissions: Json!) { addCredentialGrant(id: $id, community: $community, permissions: $permissions) { id } }',
          variables: {
            id: String(firstCredential),
            community: otherCommunity,
            permissions: JSON.stringify({ 'analysis.web.read': true, 'post.read': true, 'community.read': true }),
          },
        }),
      })
      assert.equal((await added.json()).data?.addCredentialGrant?.id, String(firstCredential))
      const contentArgs = { community: otherCommunity, thread: 'POST' }
      const contentCall = async (name, args) => {
        const reply = await request('tools/call', { name, arguments: args })
        const result = (await reply.json()).result
        assert(!result.isError, JSON.stringify(result))
        return JSON.parse(result.content[0].text)
      }
      const communityInfo = await contentCall('community', { slug: otherCommunity, incViews: false })
      assert.equal(communityInfo.community.slug, otherCommunity)
      const articles = await contentCall('post_page', {filter: {community:otherCommunity}, selection:'entries { innerId }'})
      assert.deepEqual(articles.postPage.entries.map(({ innerId }) => innerId), [process.env.MCP_E2E_CONTENT_ID])
      const article = await contentCall('post', {article: {...contentArgs, innerId: process.env.MCP_E2E_CONTENT_ID}, selection:'innerId body { markdown }'})
      assert.equal(article.post.innerId, process.env.MCP_E2E_CONTENT_ID)
      assert.equal(typeof article.post.body.markdown, 'string')
      const deniedContent = await request('tools/call', {
        name: 'community', arguments: { slug: community, incViews:false },
      })
      assert.equal((await deniedContent.json()).result.isError, true)
      const stillAllowed = await (
        await request('tools/call', {
          name: 'analysis_trends_overview',
          arguments: { community },
        })
      ).json()
      assert.notEqual(stillAllowed.result.isError, true)
      const delegatedOverview = lastDelegatedRequest
      const listCommunities = async () => {
        const response = await request('tools/call', {
          name: 'authorized_communities', arguments: {},
        })
        const payload = (await response.json()).result
        assert(!payload.isError)
        return JSON.parse(payload.content[0].text).authorizedCommunities.map(({ slug }) => slug)
      }
      assert.deepEqual(await listCommunities(), [community, otherCommunity].sort())
      await manageCredential('revokeCredentialGrant', firstCredential, community)
      assert.deepEqual(await listCommunities(), [otherCommunity])
      assert.ok(Date.now() < delegatedOverview.claims.exp * 1000)
      assert.equal((await outbound(delegatedOverview.request)).status, 403)
      const otherGrant = await (
        await request('tools/call', {
          name: 'analysis_trends_overview',
          arguments: { community: otherCommunity },
        })
      ).json()
      assert.notEqual(otherGrant.result.isError, true)
      const remainingIdentity = await (
        await request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
      ).json()
      assert.equal(JSON.parse(remainingIdentity.result.content[0].text).sessionState.user.login, expectedLogin)

      const identityDelegation = lastDelegatedRequest
      const held = Promise.withResolvers()
      const reached = Promise.withResolvers()
      beforeLifecycleCheck = () => {
        reached.resolve()
        return held.promise
      }
      const racingRefresh = refresh(firstRefresh)
      await Promise.race([
        reached.promise,
        racingRefresh.then(() => assert.fail('Expected Phoenix check')),
      ])
      try {
        await manageCredential('revokeCredential', firstCredential)
      } finally {
        beforeLifecycleCheck = undefined
        held.resolve()
      }
      assert.equal((await (await racingRefresh).json()).error, 'invalid_grant')
      assert.ok(Date.now() < identityDelegation.claims.exp * 1000)
      assert.equal((await outbound(identityDelegation.request)).status, 401)
      assert.equal(
        (await request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })).status,
        401,
      )
    } else {
      await call('/fixture/revoke?id=1', { method: 'POST' })
      const denied = await (
        await request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
      ).json()
      assert.equal(denied.result.isError, true)
      assert.equal(denied.result.content[0].text, 'MCP delegation was denied')
    }
    const phoenixRefresh = await refresh(firstRefresh)
    assert.equal(phoenixRefresh.status, 400)
    assert.equal((await phoenixRefresh.json()).error, 'invalid_grant')
    assert.equal((await replay()).status, 400)
    if (second) {
      const stillActive = await (
        await second.request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
      ).json()
      assert.notEqual(stillActive.result.isError, true)
    }
    if (!real) {
      const before = await (await call('/fixture/authorization-count')).json()
      await authorize(sessionCookie, viewer, community, false, false, true)
      assert.equal(await (await call('/fixture/authorization-count')).json(), before)
    } else {
      await authorize(sessionCookie, viewer, community, false, false, true)
      assert.equal(cancelledIssuances, 1)
    }
    if (real && process.env.MCP_E2E_FIXTURE_KEY) {
      const queryIdentity = (connection) =>
        connection.request('tools/call', { name: 'session_state', arguments: {selection: 'isValid user { login }'} })
      const original = await authorize(sessionCookie, viewer, '')
      const identity = await (await queryIdentity(original)).json()
      assert.equal(JSON.parse(identity.result.content[0].text).sessionState.user.login, expectedLogin)
      const expiredId = issuedCredential
      const expiredDelegation = lastDelegatedRequest

      const expired = await fetch(real + '/_mcp_test/expire/' + encodeURIComponent(expiredId), {
        method: 'POST',
        headers: { 'X-MCP-Test-Key': process.env.MCP_E2E_FIXTURE_KEY },
      })
      assert.equal(expired.status, 204)
      assert.ok(Date.now() < expiredDelegation.claims.exp * 1000)
      assert.equal((await outbound(expiredDelegation.request.clone())).status, 401)
      const expiredTool = await (await queryIdentity(original)).json()
      assert.equal(expiredTool.result.isError, true)
      const denied = await refresh(original.refresh_token)
      assert.equal(denied.status, 400)
      assert.equal((await denied.json()).error, 'invalid_grant')

      const replacement = await authorize(sessionCookie, viewer, '')
      const active = await (await queryIdentity(replacement)).json()
      assert.equal(JSON.parse(active.result.content[0].text).sessionState.user.login, expectedLogin)
      assert.notEqual(issuedCredential, expiredId)
      assert.ok(Date.now() < expiredDelegation.claims.exp * 1000)
      assert.equal((await outbound(expiredDelegation.request)).status, 401)
      console.log('Expired Phoenix credential rejected and fresh authorization succeeded')
    }
    if (authOrigin) {
      assert.ok(phoenixRequestIds.size > 0)
      console.log('Independent Auth HTTP token exchange passed')
    }
    phase('assertions_complete')
    console.log('Worker/KV OAuth consent, PKCE, refresh, revocation and MCP tools passed')
  } finally {
    phase('cleanup_started')
    await closeResources()
    console.log(`OAuth fixture resources closed after ${Math.round(performance.now() - startup)}ms`)
  }
}
main().catch((error) => {
  phase('failed')
  console.error(error)
  process.exitCode = 1
})
