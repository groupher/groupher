import { randomUUID } from 'node:crypto'

import type { Page, Response } from '@playwright/test'
import { JSDOM } from 'jsdom'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
} from '../../../../../packages/contracts/src/auth'
import { openAccountMenu } from '../../../fixtures/account-menu'
import { summarizePageSql, type SqlSample } from '../../../fixtures/graphql-evidence'
import { preparePostList, publishPost } from '../../../fixtures/publisher'
import { expect, test } from '../../../fixtures/users'

test.use({ siteApps: ['community'] })

test(
  'a cold public Post detail preserves its SSR article across hydration',
  { annotation: { type: 'e2e-key', description: 'community.post.detail.ssr' } },
  async ({ browser, request, sites }, testInfo) => {
    const list = await request.get(`${sites.community}/home/post`)
    expect(list.ok()).toBeTruthy()
    const listing = new JSDOM(await list.text()).window.document
    const link = [...listing.querySelectorAll('a')].find(
      (element) => element.textContent?.trim() === '如何优化接口响应时间',
    )
    const href = link?.getAttribute('href')
    expect(href).toMatch(/^\/home\/post\/\d+$/)
    const detail = new URL(href!, sites.community).href
    const context = await browser.newContext({
      serviceWorkers: 'block',
      locale: 'zh-CN',
      extraHTTPHeaders: { 'x-groupher-scenario-trace': '1' },
    })
    try {
      const page = await context.newPage()
      await testInfo.attach('ssr.post.detail', {
        contentType: 'application/json',
        body: JSON.stringify({ observations: await observeReadableDetail(page, detail, 'guest') }),
      })
    } finally {
      await context.close()
    }
  },
)

async function observeReadableDetail(
  page: Page,
  detail: string,
  identity: 'guest' | 'subscriber',
  expectedBody?: string,
) {
  await page.addInitScript(() => {
    const hydration = new MutationObserver(() => {
      if (document.documentElement.dataset.hydrated !== 'true') return
      performance.mark('scenario-hydrated')
      hydration.disconnect()
    })
    hydration.observe(document, {
      attributes: true,
      attributeFilter: ['data-hydrated'],
      subtree: true,
    })

    if (PerformanceObserver.supportedEntryTypes.includes('largest-contentful-paint')) {
      new PerformanceObserver((list) => {
        const latest = list.getEntries().at(-1)
        if (latest) performance.mark('scenario-lcp', { startTime: latest.startTime })
      }).observe({ type: 'largest-contentful-paint', buffered: true })
    }
  })
  const operations: string[] = []
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.name))
  page.on('console', (message) => {
    if (message.type() === 'error' && /hydrat/i.test(message.text())) errors.push('hydration')
  })
  page.on('request', (entry) => {
    if (entry.method() !== 'POST') return
    try {
      const body = entry.postDataJSON()
      const operation =
        body?.operationName ?? body?.query?.match(/\b(?:query|mutation)\s+(\w+)/)?.[1]
      if (operation) operations.push(operation)
    } catch {
      // Ignore POSTs without a GraphQL JSON payload.
    }
  })

  const observations = []
  const cacheProfiles =
    process.env.SCENARIO_SSR_REPEAT_WARM === '1'
      ? ['cold-browser', 'warm-browser']
      : ['cold-browser']
  for (const cache of cacheProfiles) {
    operations.length = 0
    errors.length = 0
    const response =
      cache === 'cold-browser'
        ? await page.goto(detail, { waitUntil: 'load' })
        : await page.reload({ waitUntil: 'load' })
    expect(response?.status()).toBe(200)
    const { serverGraphQL, pageSql, repeatedGraphQL } = await readTrace(response!)
    const html = await response!.text()
    const document = new JSDOM(html).window.document
    const rawBody = document.querySelector('[data-testid="article-body"]')
    const text = rawBody?.textContent?.replace(/\s+/g, ' ').trim()
    expect(text?.length).toBeGreaterThan(0)
    if (expectedBody) expect(text).toBe(expectedBody)
    expect(document.documentElement.hasAttribute('data-hydrated')).toBe(false)
    await expect(page.locator('html')).toHaveAttribute('data-hydrated', 'true')
    await expect(page.getByTestId('article-body')).toHaveText(text!)
    // Initial browser observation ends after the document load, network quiet and two paints.
    await page.waitForLoadState('networkidle')
    const observation = await page.evaluate(async () => {
      await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))
      const resources = performance
        .getEntriesByType('resource')
        .map((entry) => {
          const { name, transferSize, encodedBodySize, decodedBodySize } =
            entry as PerformanceResourceTiming
          return {
            path: new URL(name).pathname,
            transferKb: transferSize / 1000,
            encodedKb: encodedBodySize / 1000,
            decodedKb: decodedBodySize / 1000,
          }
        })
        .filter(({ path }) => /\.(js|css)$/.test(path))
      return {
        resources,
        hydrationMs: performance.getEntriesByName('scenario-hydrated').at(-1)?.startTime ?? null,
        lcpMs: performance.getEntriesByName('scenario-lcp').at(-1)?.startTime ?? null,
      }
    })
    const hydrationBytes = [...document.scripts]
      .filter((script) => !script.src && /\$TSR|__TSR/.test(script.textContent ?? ''))
      .reduce((bytes, script) => bytes + Buffer.byteLength(script.textContent ?? ''), 0)
    observations.push({
      cache,
      identity,
      outcome: 'readable',
      responseStatus: 200,
      cacheControl: await response!.headerValue('cache-control'),
      environment: process.env.SCENARIO_SSR_ENV ?? 'real-api-development',
      htmlKb: Buffer.byteLength(html) / 1000,
      hydrationKb: hydrationBytes / 1000,
      operations: [...operations],
      ...observation,
      serverGraphQL,
      pageSql,
      repeatedGraphQL,
    })
    if (process.env.CI === 'true') {
      expect(serverGraphQL?.overflow).toBe(false)
      expect(serverGraphQL?.operations.map(({ name }) => name)).toContain('Post')
    }
    expect(observation.hydrationMs).not.toBeNull()
    expect(errors).toEqual([])
    expect(operations.filter((name) => ['Post', 'PagedComments'].includes(name))).toEqual([])
  }
  return observations
}

const updateCommunitySubscription = `
  mutation UpdateCommunitySubscription($community: String!, $commandId: ID!) {
    updateCommunitySubscription(
      community: $community
      commandId: $commandId
      action: SELECT
      subscriptionId: "0"
      revision: 0
    ) {
      receipt { subscriptionId revision }
      current { subscriptionId revision paused }
    }
  }
`

const verifySubscription = `
  query VerifySubscription($slug: String!) {
    community(slug: $slug) { slug subscriptionChoicesEnabled viewerHasSubscribed }
    communitySubscriptionChoice(community: $slug) {
      current { subscriptionId revision paused }
    }
  }
`

const trashArticle = `
  mutation TrashArticle($article: ArticlePathInput!, $commandId: ID!) {
    trashArticle(article: $article, commandId: $commandId) { id }
  }
`

test(
  'a community subscriber opens the public Post directly and hydrates its signed-in shell',
  { annotation: { type: 'e2e-key', description: 'community.post.detail.ssr.subscriber' } },
  async ({ users, sites }, testInfo) => {
    const { detail, markdown } = await publishFixture(
      await users.open('owner'),
      sites.community,
      users.community,
    )
    const subscriber = await users.open('member')
    const subscription = await graphQL(subscriber, sites.community, updateCommunitySubscription, {
      community: users.community,
      commandId: randomUUID(),
    })
    const { receipt, current } = subscription.updateCommunitySubscription
    expect(receipt.subscriptionId).toMatch(/^[1-9]\d*$/)
    expect(receipt.revision).toBe(1)
    expect(current).toEqual({ ...receipt, paused: false })
    const readback = await graphQL(subscriber, sites.community, verifySubscription, {
      slug: users.community,
    })
    expect(readback.communitySubscriptionChoice?.current).toEqual(current)
    expect(readback.community).toMatchObject({
      slug: users.community,
      subscriptionChoicesEnabled: true,
      viewerHasSubscribed: true,
    })
    await subscriber.setExtraHTTPHeaders({ 'x-groupher-scenario-trace': '1' })
    const observations = await observeReadableDetail(subscriber, detail, 'subscriber', markdown)
    await openAccountMenu(subscriber)
    await testInfo.attach('ssr.post.detail', {
      contentType: 'application/json',
      body: JSON.stringify({ observations }),
    })
  },
)

test(
  'deleted and nonexistent Post URLs render their own server branches without the article body',
  { annotation: { type: 'e2e-key', description: 'community.post.detail.ssr.unavailable' } },
  async ({ users, sites, browser }, testInfo) => {
    const owner = await users.open('owner')
    const { detail, markdown, article } = await publishFixture(
      owner,
      sites.community,
      users.community,
    )
    const deleted = await graphQL(owner, sites.community, trashArticle, {
      article,
      commandId: randomUUID(),
    })
    expect(deleted.trashArticle?.id).toBeTruthy()
    // End the publisher's browser traffic before opening trace windows as a guest.
    await owner.close()
    const missing = new URL(`/${users.community}/post/2147483647`, sites.community).href
    const observations = []
    for (const [target, outcome, status, marker] of [
      [detail, 'deleted', 200, /内容已删除|Deleted content/],
      [missing, 'missing', 404, /Not found/],
    ] as const) {
      const context = await browser.newContext({
        serviceWorkers: 'block',
        locale: 'zh-CN',
        extraHTTPHeaders: { 'x-groupher-scenario-trace': '1' },
      })
      try {
        const guest = await context.newPage()
        const response = await guest.goto(target, { waitUntil: 'load' })
        expect(response?.status()).toBe(status)
        const html = await response!.text()
        expect(html).not.toContain(markdown)
        const document = new JSDOM(html).window.document
        const selector = outcome === 'deleted' ? 'article [role="status"]' : 'h1'
        expect(
          [...document.querySelectorAll(selector)].some(({ textContent }) =>
            marker.test(textContent ?? ''),
          ),
        ).toBe(true)
        expect(document.querySelector('[data-testid="article-body"]')).toBeNull()
        await expect(guest.locator('html')).toHaveAttribute('data-hydrated', 'true')
        await expect(guest.locator(selector).filter({ hasText: marker })).toBeVisible()
        await expect(guest.getByTestId('article-body')).toHaveCount(0)
        const trace = await readTrace(response!)
        if (process.env.CI === 'true') {
          expect(trace.serverGraphQL?.overflow).toBe(false)
          expect(trace.serverGraphQL?.operations.map(({ name }) => name)).toEqual(
            expect.arrayContaining(['Post', 'ArtimentStatus']),
          )
        }
        observations.push({
          cache: 'cold-browser',
          identity: 'guest',
          outcome,
          responseStatus: status,
          cacheControl: await response!.headerValue('cache-control'),
          htmlKb: Buffer.byteLength(html) / 1000,
          ...trace,
        })
      } finally {
        await context.close()
      }
    }

    await testInfo.attach('ssr.post.detail', {
      contentType: 'application/json',
      body: JSON.stringify({ observations }),
    })
  },
)

async function publishFixture(owner: Page, site: string, community: string) {
  await preparePostList(owner, site, community)
  const { title, markdown } = await publishPost(owner, community)
  await owner.reload()
  const href = await owner.getByRole('link', { name: title, exact: true }).getAttribute('href')
  expect(href).toMatch(/\/post\/[1-9]\d*$/)
  return {
    detail: new URL(href!, site).href,
    markdown,
    article: { community, thread: 'POST', innerId: href!.split('/').pop()! },
  }
}

async function graphQL(
  page: Page,
  site: string,
  query: string,
  variables: Record<string, unknown>,
) {
  const response = await page.request.post(new URL('/graphql', site).href, {
    headers: {
      [GROUPHER_AUTH_CSRF_HEADER]: GROUPHER_AUTH_CSRF_VALUE,
      origin: new URL(site).origin,
    },
    data: { query, variables },
  })
  expect(response.ok()).toBeTruthy()
  const { errors, data } = await response.json()
  expect(errors).toBeUndefined()
  expect(data).toBeTruthy()
  return data
}

async function readTrace(response: Response) {
  const header = await response.headerValue('x-groupher-scenario-graphql')
  const serverGraphQL = header
    ? (JSON.parse(header) as {
        operations: { name: string; scope: number; status: number; sql?: SqlSample }[]
        overflow: boolean
      })
    : null
  const operations = serverGraphQL?.operations ?? []
  return {
    serverGraphQL,
    pageSql: summarizePageSql(
      serverGraphQL?.overflow
        ? []
        : operations.map(({ status, sql }) => ({ succeeded: status === 200, sql })),
    ),
    repeatedGraphQL: operations.length - new Set(operations.map(({ scope }) => scope)).size,
  }
}
