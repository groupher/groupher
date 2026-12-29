import assert from 'node:assert/strict'
import { execFileSync, spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { once } from 'node:events'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'

import { build } from 'esbuild'
import { Miniflare, convertV4MiniflareOptions } from 'miniflare'

const fixtureTools = ['session_state', 'authorized_communities', 'analysis_trends_overview', 'analysis_trend_pages', 'analysis_trend_sources', 'analysis_trend_traffic']

function fixtureInput(name) {
  if (name === 'session_state') return { selection: 'user { login }' }
  if (name === 'authorized_communities') return { selection: 'slug' }
  const args = { community: 'home', selection: 'status' }
  if (name.endsWith('_pages')) args.dimension = 'PATH'
  if (name.endsWith('_sources')) args.dimension = 'DOMAIN'
  return args
}

const codex = process.env.MCP_CODEX_BINARY || 'codex'
console.log(execFileSync(codex, ['--version'], { encoding: 'utf8' }).trim())

const bundle = await build({
  entryPoints: ['test/cli-worker.ts'],
  bundle: true,
  loader: { ".graphql": "text" },
  write: false,
  format: 'esm',
  external: ['cloudflare:workers'],
})
const mf = new Miniflare(
  convertV4MiniflareOptions({
    workers: [
      {
        name: 'cli-oauth-fixture',
        modules: [{ type: 'ESModule', path: 'worker.mjs', contents: bundle.outputFiles[0].text }],
        compatibilityDate: '2026-11-25',
        kvNamespaces: ['OAUTH_KV'],
        durableObjects: { MCP_TOKENS: { className: 'McpTokens', useSQLite: true } },
      },
    ],
  }),
)
const bridge = createServer(async (request, response) => {
  try {
    const url = new URL(request.url, `http://127.0.0.1:${bridge.address().port}`)
    const init = {
      method: request.method,
      headers: request.headers,
      body: ['GET', 'HEAD'].includes(request.method) ? undefined : request,
      duplex: 'half',
      redirect: 'manual',
    }
    const result = await mf.dispatchFetch(url.href, init)
    const headers = Object.fromEntries(result.headers)
    if (result.headers.has('set-cookie')) headers['set-cookie'] = result.headers.getSetCookie()
    response.writeHead(result.status, headers)
    if (result.body) Readable.fromWeb(result.body).pipe(response)
    else response.end()
  } catch {
    response.writeHead(503).end()
  }
})

async function approveInBrowser(authorizeUrl, registeredCallback) {
  const { chromium } = await import('@playwright/test')
  const browser = await chromium.launch({ channel: 'chrome' })
  try {
    const context = await browser.newContext()
    await context.addCookies([{ name: 'cli-fixture', value: 'owner', url: authorizeUrl.origin }])
    let page = await context.newPage()
    const matchesCallback = (url) => url.href.startsWith(registeredCallback + '?')
    await context.route(matchesCallback, (route) => route.abort())

    async function submit(name) {
      const [response] = await Promise.all([
        page.waitForResponse(
          (event) =>
            event.request().method() === 'POST' && new URL(event.url()).pathname === '/authorize',
          { timeout: 5000 },
        ),
        page.getByRole('button', { name }).click({ noWaitAfter: true, timeout: 5000 }),
      ])
      assert.equal(
        response.status(),
        303,
        'Consent submission: ' +
          (response.status() === 303 ? '' : await page.locator('main').innerText()),
      )
      const redirect = new URL((await response.allHeaders()).location)
      assert.ok(matchesCallback(redirect))
      return redirect
    }

    const cancellationUrl = new URL(authorizeUrl)
    cancellationUrl.searchParams.set('state', 'fixture-cancellation')
    const loaded = await page.goto(cancellationUrl.href)
    assert.equal(new URL(page.url()).pathname, '/authorize')
    assert.equal(loaded?.status(), 200)
    assert.match(
      await page.locator('.viewer').innerText({ timeout: 3000 }),
      /当前账号 @cli-fixture/,
    )
    const canceled = await submit('取消连接')
    assert.equal(canceled.searchParams.get('error'), 'access_denied')
    assert.equal(canceled.searchParams.get('state'), cancellationUrl.searchParams.get('state'))

    page = await context.newPage()
    await page.goto(authorizeUrl.href)
    await page.locator('input[name="community"][value="home"]').check()
    const approved = await submit('允许读取')
    assert.ok(approved.searchParams.get('code'))
    assert.equal(approved.searchParams.get('state'), authorizeUrl.searchParams.get('state'))
    console.log('Chrome exercised the consent page, cancellation and a fresh authorization.')
  } finally {
    await browser.close()
  }
}

async function approveWithoutBrowser(authorizeUrl, base) {
  const consent = await fetch(authorizeUrl, { headers: { cookie: 'cli-fixture=owner' } })
  assert.equal(consent.status, 200)
  const page = await consent.text()
  const handle = /name="handle" value="([^"]+)"/.exec(page)?.[1]
  assert.ok(handle)
  const accepted = await fetch(base + '/authorize', {
    method: 'POST',
    redirect: 'manual',
    headers: {
      cookie: [
        'cli-fixture=owner',
        ...consent.headers.getSetCookie().map((value) => value.split(';')[0]),
      ].join('; '),
      origin: base,
    },
    body: new URLSearchParams({
      handle,
      viewer: 'A'.repeat(43),
      decision: 'allow',
      community: 'home',
    }),
  })
  assert.equal(accepted.status, 303)
  return new URL(accepted.headers.get('location'))
}

async function verifySdkClient(base) {
  const { Client } = await import('@modelcontextprotocol/sdk/client/index.js')
  const { StreamableHTTPClientTransport } =
    await import('@modelcontextprotocol/sdk/client/streamableHttp.js')
  const { UnauthorizedError } = await import('@modelcontextprotocol/sdk/client/auth.js')

  const redirectUrl = 'http://127.0.0.1:8615/callback/sdk-fixture'
  const registration = await fetch(base + '/fixture/register', {
    method: 'POST',
    body: JSON.stringify({ redirectUri: redirectUrl }),
  })
  assert.equal(registration.status, 200)
  const { clientId } = await registration.json()
  const state = crypto.randomUUID()
  let verifier
  let tokens
  let redirect
  const authProvider = {
    redirectUrl,
    clientMetadata: {
      redirect_uris: [redirectUrl],
      grant_types: ['authorization_code', 'refresh_token'],
      token_endpoint_auth_method: 'none',
      scope: 'mcp:read',
    },
    clientInformation: () => ({ client_id: clientId, issuer: base }),
    state: () => state,
    saveCodeVerifier: (value) => {
      verifier = value
    },
    codeVerifier: () => verifier,
    saveTokens: (value) => {
      tokens = value
    },
    tokens: () => tokens,
    redirectToAuthorization: (url) => {
      redirect = url
    },
  }
  const resource = new URL('/', base)
  const transport = new StreamableHTTPClientTransport(resource, { authProvider })
  const initial = new Client({ name: 'SDK OAuth smoke', version: '1.0.0' })
  await assert.rejects(initial.connect(transport), UnauthorizedError)
  assert.equal(redirect?.origin, base)
  const returned = await approveWithoutBrowser(redirect, base)
  assert.equal(returned.origin + returned.pathname, redirectUrl)
  assert.equal(returned.searchParams.get('state'), state)
  const code = returned.searchParams.get('code')
  assert.ok(code)
  await transport.finishAuth(code)
  assert.ok(tokens?.refresh_token)
  const client = new Client({ name: 'SDK OAuth smoke', version: '1.0.0' })
  await client.connect(new StreamableHTTPClientTransport(resource, { authProvider }))
  try {
    const { tools } = await client.listTools()
    assert.equal(tools.length, 10)
    for (const { name } of tools) {
      if (!fixtureTools.includes(name)) continue
      const args = fixtureInput(name)
      const result = await client.callTool({ name, arguments: args })
      assert.notEqual(result.isError, true, name)
      const data = JSON.parse(result.content[0].text)
      if (name === 'session_state') assert.equal(data.sessionState.user.login, 'cli-fixture')
      else if (name === 'authorized_communities') assert(Array.isArray(data.authorizedCommunities))
      else assert.equal(Object.values(data)[0].status, 'ok')
    }
    console.log('Official MCP JS SDK client: pre-registered OAuth, six baseline tools passed.')
  } finally {
    await client.close()
  }
}

const folder = await mkdtemp(join(tmpdir(), 'groupher-codex-fixture-'))
const env = { ...process.env, CODEX_HOME: folder }
const timeout = () => AbortSignal.timeout(20_000)
let login
let app
try {
  bridge.listen(0, '127.0.0.1')
  await once(bridge, 'listening')
  const base = `http://127.0.0.1:${bridge.address().port}`
  await verifySdkClient(base)
  const url = base + '/'
  const suffix = createHash('sha256').update(url).digest().subarray(0, 9).toString('base64url')
  const callbackProbe = createServer().listen(0, '127.0.0.1')
  await once(callbackProbe, 'listening')
  const callbackPort = callbackProbe.address().port
  callbackProbe.close()
  await once(callbackProbe, 'close')
  const callback = `http://127.0.0.1:${callbackPort}/callback`
  const { clientId } = await (
    await fetch(base + '/fixture/register', {
      method: 'POST',
      body: JSON.stringify({ redirectUri: `${callback}/${suffix}` }),
    })
  ).json()
  assert.ok(clientId)

  // A fixture provider keeps app-server initialization independent of any real model account.
  await writeFile(
    join(folder, 'config.toml'),
    `mcp_oauth_callback_port = ${callbackPort}
mcp_oauth_callback_url = "${callback}"
model_provider = "fixture"
model = "gpt-5.4"
mcp_oauth_credentials_store = "file"
[model_providers.fixture]
name = "Local fixture"
base_url = "${base}"
wire_api = "responses"
[mcp_servers.groupher-fixture]
url = "${url}"
[mcp_servers.groupher-fixture.oauth]
client_id = "${clientId}"
callback_url = "${callback}/${suffix}"
`,
  )
  login = spawn(codex, ['mcp', 'login', '--no-browser', 'groupher-fixture'], { env })
  const loginExit = once(login, 'exit', { signal: timeout() })
  const loginLines = []
  const authorization = new Promise((resolve) => {
    for (const input of [login.stdout, login.stderr]) {
      createInterface({ input }).on('line', (line) => {
        const match = /https?:\/\/\S+\/authorize\?\S+/.exec(line)
        if (match) resolve(new URL(match[0]))
        else loginLines.push(line.replace(/https?:\/\/\S+/g, '<url>'))
      })
    }
  })
  const authorizeUrl = await Promise.race([authorization, loginExit.then(() => null)])
  if (!authorizeUrl) {
    throw new Error(`Codex OAuth login did not begin: ${loginLines.join(' ').slice(0, 500)}`)
  }
  assert.equal(authorizeUrl.origin, base)

  if (process.env.MCP_CODEX_BROWSER === '1') {
    const browserCallback = 'http://127.0.0.1:8611/callback/browser-fixture'
    const browserRegistration = await fetch(base + '/fixture/register', {
      method: 'POST',
      body: JSON.stringify({ redirectUri: browserCallback }),
    })
    assert.ok(browserRegistration.ok)
    const browserUrl = new URL(authorizeUrl)
    browserUrl.searchParams.set('client_id', (await browserRegistration.json()).clientId)
    browserUrl.searchParams.set('redirect_uri', browserCallback)
    browserUrl.searchParams.set('state', 'fixture-browser-approval')
    await approveInBrowser(browserUrl, browserCallback)
  }
  const returned = await approveWithoutBrowser(authorizeUrl, base)
  assert.equal(returned.origin, new URL(callback).origin)
  assert.equal(returned.pathname, '/callback/' + suffix)
  assert.equal(returned.searchParams.get('state'), authorizeUrl.searchParams.get('state'))
  login.stdin.end(returned.href + '\n')
  const [exit] = await loginExit
  assert.equal(exit, 0, 'Codex token exchange failed: ' + loginLines.join(' ').slice(-350))

  const args = ['app-server', '--stdio']
  app = spawn(codex, args, { env, cwd: folder })
  const appLines = createInterface({ input: app.stdout })
  const messages = appLines[Symbol.asyncIterator]()
  const appExit = once(app, 'exit').then(() => ({ done: true }))
  let nextId = 1
  const send = (message) => app.stdin.write(JSON.stringify(message) + '\n')
  const rpc = async (method, params) => {
    const id = nextId++
    send({ jsonrpc: '2.0', id, method, params })
    const deadline = timeout()
    const expired = once(deadline, 'abort').then(() => {
      throw new Error(`Codex App Server timed out during ${method}`)
    })
    while (true) {
      const { value, done } = await Promise.race([messages.next(), appExit, expired])
      if (done) throw new Error(`Codex App Server stopped during ${method}`)
      const message = JSON.parse(value)
      if (message.id !== id) continue
      assert.ok(!message.error, `${method}: ${message.error?.message}`)
      return message.result
    }
  }
  await rpc('initialize', {
    clientInfo: { name: 'groupher-mcp-test', version: '1.0.0' },
    capabilities: { experimentalApi: true },
  })
  send({ jsonrpc: '2.0', method: 'initialized' })
  const { data } = await rpc('mcpServerStatus/list', {})
  const server = data.find((entry) => entry.name === 'groupher-fixture')
  assert.ok(server)
  assert.equal(Object.keys(server.tools).length, 10)
  const { thread } = await rpc('thread/start', { cwd: folder, ephemeral: true })
  for (const tool of Object.keys(server.tools)) {
    if (!fixtureTools.includes(tool)) continue
    const input = fixtureInput(tool)
    const result = await rpc('mcpServer/tool/call', {
      threadId: thread.id,
      server: server.name,
      tool,
      arguments: input,
    })
    assert.notEqual(result.isError, true, tool)
    const payload = JSON.parse(result.content[0].text)
    if (tool === 'session_state') assert.equal(payload.sessionState.user.login, 'cli-fixture')
    else if (tool === 'authorized_communities') assert(Array.isArray(payload.authorizedCommunities))
    else assert.equal(Object.values(payload)[0].status, 'ok')
  }
  console.log(
    'Codex CLI pre-registered OAuth login and all six baseline tools passed against the local fixture.',
  )
} finally {
  for (const child of [app, login]) {
    if (child && child.exitCode === null) {
      const exit = once(child, 'exit')
      child.kill()
      await exit
    }
  }
  bridge.closeAllConnections()
  await new Promise((resolve) => bridge.close(resolve))
  await mf.dispose()
  await rm(folder, { recursive: true })
}
