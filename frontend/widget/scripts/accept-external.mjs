// The test owns only the customer HTTPS listener. Loader, modules, preflight and GraphQL
// must come from the platform gateway for the checkout under test.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { createServer } from 'node:https'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'

import { chromium } from '@playwright/test'

const usage =
  'pnpm --filter @groupher/widget accept:external <https-platform-origin> <widget-id> [expected-post-title]'
const [platformArg, widgetId, expectedTitle] = process.argv.slice(2)
if (platformArg === '--help') {
  console.log(
    usage +
      '\nRegister https://customer.localhost:44483 as an allowed origin. Set WIDGET_TEST_PORT to use a different port.',
  )
  process.exit(0)
}
assert(platformArg && /^w_[A-Za-z0-9_-]{22}$/.test(widgetId), usage)
const platform = new URL(platformArg)
assert(
  platform.protocol === 'https:' &&
    platform.pathname === '/' &&
    !platform.search &&
    !platform.hash &&
    !platform.username &&
    !platform.password,
  usage,
)
const port = Number(process.env.WIDGET_TEST_PORT || 44483)
assert(Number.isInteger(port) && port > 0 && port < 65536, 'Invalid WIDGET_TEST_PORT')
const allowed = `https://customer.localhost:${port}`
const denied = `https://unregistered.localhost:${port}`
assert(platform.origin !== allowed && platform.origin !== denied)
const endpoint = new URL('/api/widget/graphql', platform)
endpoint.searchParams.set('widgetId', widgetId)
const loaderUrl = new URL('/widget/v1.js', platform).href
const pageHtml = `<!doctype html><html lang="en"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Widget customer acceptance</title>
<style>button { display: none !important; } :root { --color-card: magenta; }</style>
<script defer src="${loaderUrl}" data-widget-id="${widgetId}"></script></html>`

const certDir = await mkdtemp(join(tmpdir(), 'groupher-widget-customer-'))
let browser, server
try {
  const keyPath = join(certDir, 'key.pem')
  const certPath = join(certDir, 'cert.pem')
  execFileSync(
    'openssl',
    [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=customer.localhost',
      '-addext',
      'subjectAltName=DNS:customer.localhost,DNS:unregistered.localhost',
      '-keyout',
      keyPath,
      '-out',
      certPath,
    ],
    { stdio: 'pipe' },
  )
  server = createServer(
    { key: await readFile(keyPath), cert: await readFile(certPath) },
    (req, res) => {
      if (req.url !== '/') {
        res.writeHead(404)
        res.end()
        return
      }
      res.writeHead(200, {
        'Content-Type': 'text/html; charset=utf-8',
        'Cache-Control': 'no-store',
      })
      res.end(pageHtml)
    },
  )
  await new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(port, '127.0.0.1', resolve)
  })
  browser = await chromium.launch({
    channel: process.env.PLAYWRIGHT_USE_SYSTEM_CHROME === '1' ? 'chrome' : undefined,
    args: [
      '--host-resolver-rules=MAP customer.localhost 127.0.0.1,MAP unregistered.localhost 127.0.0.1',
    ],
  })
  const context = await browser.newContext({
    ignoreHTTPSErrors: true,
    viewport: { width: 1100, height: 900 },
  })
  const page = await context.newPage()
  const cdp = await context.newCDPSession(page)
  const requests = new Map()
  cdp.on('Network.requestWillBeSent', ({ requestId, request }) => {
    requests.set(requestId, { method: request.method, url: request.url })
  })
  cdp.on('Network.responseReceived', ({ requestId, response }) => {
    const request = requests.get(requestId)
    if (request) Object.assign(request, { status: response.status, headers: response.headers })
  })
  await cdp.send('Network.enable')
  const contents = []
  page.on('response', (response) => {
    if (response.url() === endpoint.href && response.request().method() === 'POST')
      contents.push(response)
  })
  page.on('pageerror', (error) => console.error('Customer page error:', error.message))

  const byPlatform = () =>
    [...requests.values()].filter((r) => new URL(r.url).origin === platform.origin)
  const preflights = () =>
    byPlatform().filter((r) => r.method === 'OPTIONS' && r.url === endpoint.href)
  const allowedHeader = (request) =>
    Object.entries(request.headers ?? {}).find(
      ([name]) => name.toLowerCase() === 'access-control-allow-origin',
    )?.[1]
  const operation = (response) => response.request().postDataJSON().operation
  const appearanceResponse = page.waitForResponse(
    (response) => response.url() === endpoint.href && response.request().method() === 'GET',
  )
  await page.goto(allowed)
  const config = await appearanceResponse
  assert.equal(config.status(), 200)
  const appearance = await config.json()
  const trigger = page.getByRole('button', { name: 'Community updates' })
  await trigger.waitFor()
  assert.deepEqual(
    byPlatform().map((r) => r.url),
    [loaderUrl, endpoint.href],
    'Before click only loader and appearance should be fetched',
  )
  assert.equal(await trigger.evaluate((el) => getComputedStyle(el).position), 'fixed')
  const theme = appearance.theme === 'dark' ? 'Dark' : 'Light'
  const expectedColor = appearance[`accent${theme}`]
  assert.equal(
    await trigger.evaluate((el, color) => {
      const canvas = document.createElement('canvas').getContext('2d')
      canvas.fillStyle = getComputedStyle(el).backgroundColor
      return canvas.fillStyle === color.toLowerCase()
    }, expectedColor),
    true,
  )
  await trigger.click()
  const dialog = page.getByRole('dialog')
  await dialog.waitFor()
  await dialog.getByRole('tab', { name: 'Post', exact: true }).waitFor()
  assert.equal(await dialog.evaluate((el) => el.offsetWidth), 384)
  assert.equal(
    await dialog.evaluate((el) => getComputedStyle(el).getPropertyValue('--accent').trim()),
    `light-dark(${appearance.accentLight}, ${appearance.accentDark})`,
  )
  assert.deepEqual(
    await dialog
      .getByRole('tab')
      .allTextContents()
      .then((xs) => xs.map((x) => x.trim())),
    ['Post', 'Kanban', 'Changelog', 'Doc'],
    'Fixture must enable all four public views',
  )
  assert.equal(contents.length, 1, 'First open requires one content request')
  const bootstrap = contents[0]
  assert.equal(operation(bootstrap), 'WidgetBootstrap')
  assert.equal(bootstrap.status(), 200)
  assert.equal(await bootstrap.headerValue('access-control-allow-origin'), allowed)
  assert.match((await bootstrap.headerValue('vary')) || '', /\borigin\b/i)
  assert(
    preflights().some((r) => r.status === 204 && allowedHeader(r) === allowed),
    'Allowlisted browser preflight must return an exact allowed Origin',
  )
  const payload = await bootstrap.json()
  const first = payload.data.widgetBootstrap.content.items[0]
  assert(first?.title && first.url, 'Fixture needs a published Post with a public link')
  await dialog
    .getByRole('link', { name: expectedTitle ?? first.title, exact: false })
    .first()
    .waitFor()
  const firstLink = dialog.locator('a').filter({ hasText: first.title }).first()
  assert.equal(await firstLink.getAttribute('href'), new URL(first.url).href)

  const modules = byPlatform().filter((r) => new URL(r.url).pathname.startsWith('/widget/assets/'))
  assert(
    modules.length > 0 &&
      modules.every((r) => r.status === 200 && [allowed, '*'].includes(allowedHeader(r))),
    'Hashed runtime and imported modules must be served with CORS',
  )
  assert.equal(await dialog.getByRole('button', { name: 'Expand' }).count(), 0)
  const operations = [
    ['Kanban', 'WidgetKanban', 'widgetKanban'],
    ['Changelog', 'WidgetChangelog', 'widgetChangelog'],
    ['Doc', 'WidgetDocTree', 'widgetDocTree'],
  ]
  for (const [label, name, field] of operations) {
    const arriving = page.waitForResponse(
      (r) => r.url() === endpoint.href && r.request().method() === 'POST' && operation(r) === name,
    )
    await dialog.getByRole('tab', { name: label, exact: true }).click()
    const response = await arriving
    assert.equal(response.status(), 200)
    const data = (await response.json()).data[field]
    assert(Array.isArray(data.items))
    if (data.items.length)
      await dialog.getByText(data.items[0].title, { exact: true }).first().waitFor()
    else await dialog.getByText('Nothing published here yet.').waitFor()
  }
  await dialog.getByRole('button', { name: 'Expand' }).click()
  await dialog.evaluate(async (el) => {
    void el.offsetWidth
    await Promise.all(el.getAnimations().map((animation) => animation.finished))
  })
  assert.equal((await dialog.boundingBox()).width, 475)
  assert.equal(contents.length, 4)
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'hidden' })
  assert(
    await trigger.evaluate((el) => el.getRootNode().activeElement === el),
    'Focus should return to the trigger',
  )
  await page.setViewportSize({ width: 390, height: 844 })
  await trigger.click()
  assert(await dialog.evaluate((el) => el.matches(':modal')))
  assert.equal(await dialog.evaluate((el) => el.offsetWidth), 390)
  assert.equal(contents.length, 4, 'Reopening reuses loaded views')
  await page.keyboard.press('Escape')

  async function probe(targetPage, mixed) {
    return targetPage.evaluate(
      async ({ url, mixed }) => {
        try {
          const response = await fetch(url, {
            method: 'POST',
            credentials: 'omit',
            headers: {
              'Content-Type': 'application/json',
              ...(mixed ? { Authorization: 'Bearer widget-acceptance-invalid' } : {}),
            },
            body: JSON.stringify({ operation: 'WidgetBootstrap', variables: {} }),
          })
          return {
            status: response.status,
            code: (await response.json()).errors?.[0]?.extensions?.code,
          }
        } catch (error) {
          return { error: error.name }
        }
      },
      { url: endpoint.href, mixed },
    )
  }
  assert.deepEqual(
    await probe(page, true),
    { status: 400, code: 'WIDGET_MIXED_CREDENTIALS' },
    'Registered external origin must read the Edge error',
  )
  const other = await context.newPage()
  await other.goto(denied)
  assert.deepEqual(
    await probe(other, false),
    { error: 'TypeError' },
    'Unregistered origin must not read the response',
  )
  console.log(
    JSON.stringify(
      {
        platform: platform.origin,
        origin: allowed,
        bootstrapStatus: bootstrap.status(),
        community: payload.data.widgetBootstrap.community.slug,
        post: first.title,
        officialPostUrl: first.url,
        bootstrapGzipBytes: gzipSync(await bootstrap.body(), { level: 9 }).length,
        modulePaths: modules.map((r) => new URL(r.url).pathname),
        tabs: ['WidgetBootstrap', ...operations.map(([, name]) => name)],
        compactWidth: 384,
        expandedWidth: 475,
        mobileWidth: 390,
        mixedCredentialsStatus: 400,
        unregisteredOriginBlocked: true,
      },
      null,
      2,
    ),
  )
} finally {
  await browser?.close()
  if (server?.listening) await new Promise((resolve) => server.close(resolve))
  await rm(certDir, { recursive: true, force: true })
}
