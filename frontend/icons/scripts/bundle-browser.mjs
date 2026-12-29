import { readFile } from 'node:fs/promises'
import path from 'node:path'
import { setTimeout } from 'node:timers/promises'

import { expect } from '@playwright/test'
import { getOperationAST, parse } from 'graphql'

import { resolvePublicRoute } from '../../../packages/route-contract/src/index.ts'
import { replayIconDistribution } from './bundle-distribution.mjs'
import { bytesByEncoding, getAssetFile, sha256, sumSizes } from './bundle-evidence.mjs'
import { createSsrReplay, replayPlatformGraphql } from './bundle-ssr.mjs'

const contentTypes = new Map([
  ['.css', 'text/css; charset=utf-8'],
  ['.html', 'text/html; charset=utf-8'],
  ['.js', 'text/javascript; charset=utf-8'],
  ['.json', 'application/json'],
  ['.svg', 'image/svg+xml'],
  ['.wasm', 'application/wasm'],
  ['.woff2', 'font/woff2'],
  ['.avif', 'image/avif'],
  ['.jpeg', 'image/jpeg'],
  ['.jpg', 'image/jpeg'],
  ['.png', 'image/png'],
  ['.webp', 'image/webp'],
])

export const browserDefaults = {
  cache: 'cold-browser-context-cache-disabled',
  serviceWorkers: 'block',
  locale: 'en-US',
  timezoneId: 'UTC',
  viewport: { width: 1440, height: 900 },
  colorScheme: 'light',
  readyWaitMs: 500,
  activityTimeoutMs: 15_000,
}

function publicUrl(source) {
  if (!source || !/^[a-z]+:/i.test(source)) return undefined
  const url = new URL(source)
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return url.protocol
  const query = url.search ? `?query-sha256=${sha256(url.search)}` : ''
  return `${url.origin}${url.pathname}${query}`
}

function chainFrom(initiator, documentUrl) {
  const parents = []
  for (let stack = initiator.stack; stack; stack = stack.parent) {
    for (const frame of stack.callFrames) {
      if (!frame.url) continue
      const parent = publicUrl(frame.url)
      if (parent && !parents.includes(parent)) parents.push(parent)
    }
  }
  return {
    type: initiator.type,
    source: publicUrl(initiator.url ?? documentUrl),
    stack: parents,
  }
}

function classifyResource(type, url, mimeType) {
  const file = new URL(url).pathname
  if (type === 'Document') return 'html'
  if (type === 'Script' || /\.[cm]?js$/i.test(file) || /(?:java|ecma)script/.test(mimeType))
    return 'js'
  if (type === 'Stylesheet' || /\.css$/i.test(file)) return 'css'
  if (type === 'Font' || /\.(?:woff2?|ttf|otf)$/i.test(file)) return 'font'
  if (file.endsWith('.svg') || mimeType.startsWith('image/svg')) {
    return /sprite/i.test(file) ? 'sprite' : 'svg'
  }
  return 'other'
}

const widgetFixtureId = 'w_AAECAwQFBgcICQoLDA0ODw'

function widgetFixture(request) {
  if (request.method() === 'GET') {
    return {
      theme: 'system',
      wallpaper: 'none',
      accentLight: '#2563eb',
      accentDark: '#2563eb',
      inkLight: '#ffffff',
      inkDark: '#ffffff',
    }
  }
  if (request.method() === 'POST' && request.postDataJSON()?.operation === 'WidgetBootstrap') {
    return {
      data: {
        widgetBootstrap: {
          community: { slug: 'example', title: 'Example community', logo: null },
          views: ['post'],
          content: { view: 'post', viewAllUrl: 'https://groupher.com/example/post', items: [] },
        },
      },
    }
  }
  return null
}

async function servePrerender(context, browserUrl, host, artifacts) {
  const artifactRoot = artifacts.client
  await context.route('**/*', async (route) => {
    const request = route.request()
    const url = new URL(request.url())
    if (url.origin !== browserUrl.origin) {
      await route.abort('blockedbyclient')
      return
    }

    if (
      host === 'widget' &&
      browserUrl.hostname === 'icon-bundle-artifact.invalid' &&
      request.resourceType() === 'fetch'
    ) {
      if (
        url.pathname === `/api/widgets/${widgetFixtureId}/session/account` &&
        request.method() === 'POST' &&
        request.postDataJSON()?.issue === false
      ) {
        // The anonymous demo checks for a signed-in account without issuing a credential.
        return route.fulfill({ status: 204 })
      }
      if (url.searchParams.get('widgetId') === widgetFixtureId) {
        const fixture = widgetFixture(request)
        if (fixture) return route.fulfill({ json: fixture })
      }
    }

    if (url.pathname.startsWith('/icons/')) {
      const response = await replayIconDistribution(
        artifacts.iconDirectory,
        artifacts.iconInventory,
        url.pathname.slice('/icons'.length),
      )
      if (response) return fulfillReplay(route, response)
    }

    const relative = getAssetFile(url.href, host)
    const file = path.resolve(
      artifactRoot,
      path.extname(relative) ? relative : path.join(relative, 'index.html'),
    )
    if (!file.startsWith(`${path.resolve(artifactRoot)}${path.sep}`)) {
      await route.fulfill({ status: 400, body: 'Invalid artifact path' })
      return
    }
    const body = await readFile(file).catch((error) => {
      if (error.code === 'ENOENT' || error.code === 'EISDIR') return null
      throw error
    })
    await route.fulfill(
      body
        ? { body, contentType: contentTypes.get(path.extname(file)) ?? 'application/octet-stream' }
        : { status: 404, body: 'Artifact not found' },
    )
  })
}

async function serveSsrReplay(context, browserUrl, host, artifacts, worker, profile) {
  const publicAssets = `https://${host}.groupher.com`
  await context.route('**/*', async (route) => {
    const browserRequest = route.request()
    const url = new URL(browserRequest.url())
    const isLocal = url.origin === browserUrl.origin
    const isBuildAsset = url.origin === publicAssets && url.pathname.startsWith('/assets/')
    if (!isLocal && !isBuildAsset) return route.abort('blockedbyclient')

    if (isLocal && url.pathname.startsWith('/icons/')) {
      const response = await replayIconDistribution(
        artifacts.iconDirectory,
        artifacts.iconInventory,
        url.pathname.slice('/icons'.length),
      )
      if (response) return fulfillReplay(route, response)
    }

    const platform =
      host === 'community' && isLocal
        ? resolvePublicRoute({
            hostname: 'groupher.com',
            pathname: url.pathname,
            method: browserRequest.method(),
          })
        : null
    if (platform?.requestHeaderPolicy === 'graphql-browser-clean') {
      const response = await replayPlatformGraphql(
        browserRequest,
        profile.bindings.GRAPHQL_ENDPOINT,
      )
      return fulfillReplay(route, response)
    }

    if (browserRequest.method() === 'GET' && path.extname(url.pathname)) {
      const usePlatform = platform?.routeClass === 'landing-asset' && artifacts.platformAssets
      const directory = usePlatform ? artifacts.platformAssets : artifacts.client
      const resource = usePlatform ? platform.pathname : url.href
      const file = path.resolve(directory, getAssetFile(resource, usePlatform ? 'landing' : host))
      if (file.startsWith(`${path.resolve(directory)}${path.sep}`)) {
        const content = await readFile(file).catch((error) => {
          if (error.code !== 'ENOENT' && error.code !== 'EISDIR') throw error
          return null
        })
        if (content)
          return route.fulfill({
            body: content,
            contentType: contentTypes.get(path.extname(file)) ?? 'application/octet-stream',
            headers: {
              'access-control-allow-origin': browserUrl.origin,
              'cross-origin-resource-policy': 'cross-origin',
            },
          })
      }
      if (isBuildAsset || usePlatform)
        return route.fulfill({ status: 404, body: 'Build asset not found' })
    }

    const response = await worker.dispatchFetch(url.href, {
      method: browserRequest.method(),
      headers: await browserRequest.allHeaders(),
      ...(browserRequest.postDataBuffer() && { body: browserRequest.postDataBuffer() }),
      redirect: 'manual',
    })
    return fulfillReplay(route, response)
  })
}

async function fulfillReplay(route, response) {
  const headers = Object.fromEntries(response.headers)
  delete headers['content-encoding']
  delete headers['content-length']
  return route.fulfill({
    status: response.status,
    headers,
    body: Buffer.from(await response.arrayBuffer()),
  })
}

function createNetworkLog(session) {
  const requests = []
  const active = new Map()
  const bodyReads = []
  let phase = 'first'
  let interactionId = null
  let capture = true

  session.on('Network.requestWillBeSent', (event) => {
    if (!capture || !/^https?:/.test(event.request.url)) return
    if (event.redirectResponse) {
      const previous = active.get(event.requestId)
      if (previous) {
        previous.status = event.redirectResponse.status
        previous.transferBytes = event.redirectResponse.encodedDataLength
      }
    }
    const current = {
      phase,
      ...(interactionId && { interactionId }),
      url: publicUrl(event.request.url),
      method: event.request.method,
      type: event.type,
      resource: classifyResource(event.type, event.request.url, ''),
      initiator: chainFrom(event.initiator, event.documentURL),
      status: null,
      transferBytes: null,
      content: null,
      sha256: null,
    }
    requests.push(current)
    active.set(event.requestId, current)
  })

  session.on('Network.responseReceived', (event) => {
    const request = active.get(event.requestId)
    if (!request) return
    request.status = event.response.status
    request.type = event.type
    request.resource = classifyResource(event.type, request.url, event.response.mimeType)
    request.cached = Boolean(event.response.fromDiskCache || event.response.fromServiceWorker)
  })

  session.on('Network.loadingFinished', (event) => {
    const request = active.get(event.requestId)
    if (!request) return
    request.transferBytes = event.encodedDataLength
    if (!['html', 'js', 'css', 'svg', 'sprite', 'font'].includes(request.resource)) return
    bodyReads.push(
      session.send('Network.getResponseBody', { requestId: event.requestId }).then(
        async ({ body, base64Encoded }) => {
          const bytes = Buffer.from(body, base64Encoded ? 'base64' : 'utf8')
          request.sha256 = sha256(bytes)
          request.content = await bytesByEncoding(bytes)
        },
        (error) => {
          request.bodyError = error.message
        },
      ),
    )
  })

  session.on('Network.loadingFailed', (event) => {
    const request = active.get(event.requestId)
    if (request) request.networkError = event.errorText
  })

  return {
    requests,
    beginInteraction(id) {
      phase = 'interaction'
      interactionId = id
    },
    endInteraction() {
      interactionId = null
    },
    get phase() {
      return phase
    },
    async finish() {
      capture = false
      await Promise.all(bodyReads)
    },
  }
}

function summarizePhase(items) {
  const unique = [...new Map(items.map((item) => [item.url, item])).values()]
  const categories = ['js', 'css', 'html', 'svg', 'sprite', 'font']
  return {
    requests: items.length,
    uniqueResources: unique.length,
    browserTransferBytes: items.reduce((sum, item) => sum + (item.transferBytes ?? 0), 0),
    resources: Object.fromEntries(
      categories.map((category) => {
        const responses = unique.filter(
          (item) => item.resource === category && item.status >= 200 && item.status < 300,
        )
        const sizes = responses.map((item) => item.content).filter(Boolean)
        const bytes = sizes.length === responses.length ? sumSizes(sizes) : null
        return [category, { count: responses.length, complete: bytes !== null, bytes }]
      }),
    ),
  }
}

async function performInteraction(page, step, timeout) {
  const item = page.locator(step.selector).first()
  if (step.scrollTo) {
    const frame = page.locator(step.scrollTo).first()
    await expect
      .poll(
        async () => {
          await frame.scrollIntoViewIfNeeded({ timeout })
          return item.isVisible()
        },
        { timeout },
      )
      .toBe(true)
  }
  const assertion = step.assertion
  if (!assertion?.type) throw new Error('Missing required assertion')
  const target = assertion.selector ? page.locator(assertion.selector).first() : null
  let verify
  switch (assertion.type) {
    case 'visible':
    case 'hidden':
    case 'detached': {
      if (!target) throw new Error('Missing assertion selector')
      const visible = await target.isVisible()
      if (assertion.type === 'visible' ? visible : !visible) {
        throw new Error('Interaction assertion was already satisfied before the action')
      }
      verify = () => target.waitFor({ state: assertion.type, timeout })
      break
    }
    case 'attribute-changed': {
      if (!target || !assertion.attribute)
        throw new Error('Missing assertion selector or attribute')
      const previous = await target.getAttribute(assertion.attribute, { timeout })
      if (previous === null) throw new Error('Original attribute was absent')
      verify = async () => {
        await expect
          .poll(() => target.getAttribute(assertion.attribute, { timeout }), { timeout })
          .not.toBe(previous)
        if ((await target.getAttribute(assertion.attribute, { timeout })) === null) {
          throw new Error('Attribute was removed instead of changed')
        }
      }
      break
    }
    case 'path-changed': {
      if (!assertion.prefix?.startsWith('/')) throw new Error('Missing absolute path prefix')
      const previous = new URL(page.url())
      const pathname = (value) => value.replace(/\/$/, '')
      verify = async () => {
        await page.waitForURL(
          (url) =>
            url.origin === previous.origin &&
            pathname(url.pathname) !== pathname(previous.pathname) &&
            url.pathname.startsWith(assertion.prefix),
          { timeout, waitUntil: 'domcontentloaded' },
        )
        if (assertion.ready) {
          await page.locator(assertion.ready).first().waitFor({ state: 'visible', timeout })
        }
      }
      break
    }
    default:
      throw new Error(`Unknown measurement assertion: ${assertion.type}`)
  }
  if (step.action === 'click') await item.click()
  else if (step.action === 'hover') await item.hover()
  else if (step.action === 'press') await item.press(step.key)
  else throw new Error(`Unknown measurement interaction: ${step.action}`)
  await verify()
}

export async function measureInteractions(page, route, options, network) {
  const requiredInteractions = route.requiredInteractions ?? []
  const steps = route.interactions ?? []
  const interactions = []
  const known = new Set()
  for (const step of steps) {
    if (!step.id || known.has(step.id)) {
      interactions.push({
        id: step.id ?? null,
        status: 'unmeasured',
        reason: 'Missing or duplicate interaction ID',
      })
      continue
    }
    known.add(step.id)
    const info = { id: step.id, action: step.action, assertion: step.assertion }
    const started = performance.now()
    network.beginInteraction(step.id)
    try {
      await performInteraction(page, step, options.activityTimeoutMs)
      interactions.push({
        ...info,
        status: 'passed',
        durationMs: Math.round(performance.now() - started),
      })
    } catch (error) {
      interactions.push({
        ...info,
        status: 'failed',
        durationMs: Math.round(performance.now() - started),
        reason: error.message.slice(0, 500),
      })
    } finally {
      await setTimeout(options.readyWaitMs)
      network.endInteraction()
    }
  }
  for (const id of requiredInteractions) {
    if (!known.has(id))
      interactions.push({
        id,
        status: 'unmeasured',
        reason: 'Required interaction has no executed step',
      })
  }
  const interactionEvidence = interactions.some(({ status }) => status !== 'passed')
    ? 'unmeasured'
    : requiredInteractions.length
      ? 'measured'
      : 'not-required'
  return { requiredInteractions, interactions, interactionEvidence }
}

const operationName = /^[A-Za-z_][A-Za-z0-9_]*$/
const reasonCode = (value) =>
  (typeof value === 'string' || Number.isSafeInteger(value)) &&
  /^[A-Za-z0-9_.:-]{1,100}$/.test(String(value))
    ? String(value)
    : null

export function graphqlPolicy(route, profile) {
  const requiredOperations = [
    ...new Set([
      ...(route.graphql?.requiredOperations ?? []),
      ...(profile?.graphql?.requiredOperations ?? []),
    ]),
  ].sort()
  if (!requiredOperations.every((name) => typeof name === 'string' && operationName.test(name))) {
    throw new Error('Invalid required GraphQL operation')
  }
  const allowedFailures = (profile?.graphql?.allowedFailures ?? []).map((rule) => {
    if (
      profile.role !== 'anonymous' ||
      typeof rule.operation !== 'string' ||
      !operationName.test(rule.operation) ||
      typeof rule.ready !== 'string' ||
      !rule.ready.trim() ||
      !Array.isArray(rule.reasonCodes) ||
      !rule.reasonCodes.length ||
      !rule.reasonCodes.every(reasonCode)
    )
      throw new Error('Invalid anonymous GraphQL failure allowance')
    return {
      operation: rule.operation,
      ready: rule.ready,
      reasonCodes: rule.reasonCodes.map(reasonCode).sort(),
    }
  })
  return { requiredOperations, allowedFailures }
}

function isGraphqlRequest(request) {
  const url = new URL(request.url())
  // A Widget appearance GET shares the endpoint but does not execute GraphQL.
  if (
    request.method() === 'GET' &&
    url.searchParams.has('widgetId') &&
    !url.searchParams.has('query')
  ) {
    return false
  }
  return (
    ['GET', 'POST'].includes(request.method()) &&
    /(?:^|\/)graphql\/?$/.test(new URL(request.url()).pathname)
  )
}

function readOperation(request) {
  try {
    const input =
      request.method() === 'GET'
        ? Object.fromEntries(new URL(request.url()).searchParams)
        : request.postDataJSON()
    if (typeof input?.query !== 'string') {
      return typeof input?.operation === 'string' ? input.operation : null
    }
    return (
      getOperationAST(parse(input.query), input.operationName ?? undefined)?.name?.value ?? null
    )
  } catch {
    return null
  }
}

const isRecord = (value) => value !== null && typeof value === 'object' && !Array.isArray(value)

export function classifyGraphqlResponse({ operation, status, payload, phase }) {
  const errors = Array.isArray(payload?.errors) ? payload.errors : []
  const reasons = errors.map((error) =>
    reasonCode(error?.extensions?.reasonCode ?? error?.extensions?.code),
  )
  const result =
    status < 200 || status >= 300
      ? 'transport-error'
      : !isRecord(payload) || (Object.hasOwn(payload, 'errors') && !Array.isArray(payload.errors))
        ? 'malformed'
        : errors.length
          ? 'graphql-error'
          : !isRecord(payload.data)
            ? 'malformed'
            : 'ok'
  return { operation, status, phase, result, reasons }
}

export function verifyGraphql(policy, observations, visibleAllowances) {
  const invalid = []
  const allowed = []
  const completed = new Set()
  for (const observation of observations) {
    if (observation.result === 'ok') {
      completed.add(observation.operation)
      continue
    }
    const exception = visibleAllowances.find(
      (rule) =>
        observation.status === 200 &&
        observation.phase === 'first' &&
        observation.result === 'graphql-error' &&
        rule.operation === observation.operation &&
        JSON.stringify(rule.reasonCodes) === JSON.stringify([...observation.reasons].sort()),
    )
    if (exception) allowed.push({ ...observation, ready: exception.ready })
    else invalid.push(observation)
  }
  const missing = policy.requiredOperations.filter((name) => !completed.has(name))
  return { ...policy, observations, allowed, invalid, missing }
}

export async function measureBrowserRoute({
  browser,
  url,
  route,
  host,
  profile,
  artifacts,
  screenshot,
  options,
}) {
  const browserUrl = new URL(url)
  const context = await browser.newContext({
    viewport: options.viewport,
    colorScheme: options.colorScheme,
    serviceWorkers: options.serviceWorkers,
    locale: options.locale,
    timezoneId: options.timezoneId,
    storageState: profile.storageState,
  })
  let worker = null
  try {
    if (profile.fixtureTokenEnv) {
      if (profile.mode !== 'ssr-replay' || !browserUrl.hostname.endsWith('.invalid')) {
        throw new Error('Replay fixture tokens require an isolated .invalid host')
      }
      const token =
        /^ICONS_BUNDLE_[A-Z0-9_]+$/.test(profile.fixtureTokenEnv) &&
        process.env[profile.fixtureTokenEnv]
      if (!token) throw new Error('The scoped fixture login did not supply a replay token')
      await context.addCookies([
        {
          name: 'groupher-auth.token',
          value: token,
          url: browserUrl.origin,
          httpOnly: true,
          secure: true,
        },
        { name: 'groupher-auth.signed-in', value: '1', url: browserUrl.origin, secure: true },
      ])
    }
    if (profile.mode === 'ssr-replay') {
      worker = await createSsrReplay(artifacts, profile)
      await serveSsrReplay(context, browserUrl, host, artifacts, worker, profile)
    }
    if (profile.mode === 'artifact') await servePrerender(context, browserUrl, host, artifacts)
    const page = await context.newPage()
    page.setDefaultTimeout(options.activityTimeoutMs)
    const session = await context.newCDPSession(page)
    const network = createNetworkLog(session)
    await session.send('Network.enable', {
      maxTotalBufferSize: 64 * 1024 * 1024,
      maxResourceBufferSize: 12 * 1024 * 1024,
    })
    await session.send('Network.setCacheDisabled', { cacheDisabled: true })

    const runtimeErrors = []
    const pageErrors = []
    const policy = graphqlPolicy(route, profile)
    const graphqlReads = []
    const visibleAllowances = []
    const readGraphql = (response) => {
      const request = response.request()
      if (!isGraphqlRequest(request)) return
      const operation = readOperation(request)
      const status = response.status()
      const phase = network.phase
      graphqlReads.push(
        Promise.race([
          response.json().catch(() => null),
          setTimeout(options.activityTimeoutMs, null, { ref: false }),
        ]).then((payload) => classifyGraphqlResponse({ operation, status, payload, phase })),
      )
    }
    const readGraphqlFailure = (request) => {
      if (!isGraphqlRequest(request) || request.failure()?.errorText === 'net::ERR_ABORTED') return
      graphqlReads.push(
        Promise.resolve({
          operation: readOperation(request),
          status: null,
          phase: network.phase,
          result: 'transport-error',
          reasons: [],
        }),
      )
    }
    page.on('response', readGraphql)
    page.on('requestfailed', readGraphqlFailure)
    page.on('pageerror', (error) => pageErrors.push(error.message.slice(0, 300)))
    page.on('console', (message) => {
      if (message.type() === 'error') runtimeErrors.push(message.text().slice(0, 300))
    })

    let readyMs = null
    let screenshotTaken = false
    const validation = []
    const requiredInteractions = route.requiredInteractions ?? []
    let evidence = {
      requiredInteractions,
      interactions: requiredInteractions.map((id) => ({
        id,
        status: 'unmeasured',
        reason: 'Route did not reach the interaction phase',
      })),
      interactionEvidence: requiredInteractions.length ? 'unmeasured' : 'not-required',
    }
    const started = performance.now()
    try {
      const response = await page.goto(browserUrl.href, { waitUntil: 'load' })
      if (!response?.ok())
        throw new Error(`Navigation returned ${response?.status() ?? 'no response'}`)
      const final = new URL(page.url())
      if (
        final.origin !== browserUrl.origin ||
        final.pathname.replace(/\/$/, '') !== browserUrl.pathname.replace(/\/$/, '')
      ) {
        throw new Error(`Navigation redirected to ${publicUrl(page.url())}`)
      }
      await page.locator(route.ready).first().waitFor({ state: 'visible' })
      readyMs = Math.round(performance.now() - started)
      await setTimeout(options.readyWaitMs)
      if (screenshot) {
        await page.screenshot({ path: screenshot, animations: 'disabled', timeout: 5_000 })
        screenshotTaken = true
      }
      for (const rule of policy.allowedFailures) {
        if (await page.locator(rule.ready).first().isVisible()) visibleAllowances.push(rule)
      }
      evidence = await measureInteractions(page, route, options, network)
    } catch (error) {
      validation.push(error.message.slice(0, 500))
    }

    page.off('response', readGraphql)
    page.off('requestfailed', readGraphqlFailure)
    await network.finish()
    const graphql = verifyGraphql(policy, await Promise.all(graphqlReads), visibleAllowances)
    for (const { operation, result, status, reasons } of graphql.invalid) {
      validation.push(
        `GraphQL ${operation ?? '(unknown operation)'} ${result} (HTTP ${status ?? 'unavailable'}${reasons.length ? `, ${reasons.map((reason) => reason ?? 'unknown reason').join(', ')}` : ''})`,
      )
    }
    for (const operation of graphql.missing)
      validation.push(`Required GraphQL operation ${operation} did not complete successfully`)
    const fail = network.requests
      .filter((request) => new URL(request.url).origin === browserUrl.origin)
      .filter(
        (request) =>
          request.status >= 400 ||
          (request.networkError && ['js', 'css', 'html'].includes(request.resource)),
      )
      .map((request) => `${request.status ?? request.networkError} ${request.url}`)
    validation.push(...fail, ...pageErrors)
    return {
      status: validation.length
        ? 'invalid'
        : evidence.interactionEvidence === 'unmeasured'
          ? 'unmeasured'
          : 'measured',
      ...evidence,
      interactions: evidence.interactions.map((item) => ({
        ...item,
        ...(item.status !== 'unmeasured' && {
          network: summarizePhase(
            network.requests.filter((request) => request.interactionId === item.id),
          ),
        }),
      })),
      readyMs,
      finalUrl: publicUrl(page.url()),
      trace: network.requests,
      first: summarizePhase(network.requests.filter((request) => request.phase === 'first')),
      interaction: summarizePhase(
        network.requests.filter((request) => request.phase === 'interaction'),
      ),
      validation,
      consoleErrors: runtimeErrors,
      graphql,
      graphqlFailures: graphql.invalid,
      screenshot: screenshotTaken ? path.basename(screenshot) : null,
    }
  } finally {
    await context.close()
    await worker?.dispose()
  }
}
