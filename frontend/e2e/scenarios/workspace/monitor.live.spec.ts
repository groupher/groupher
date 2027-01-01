import { createHash, randomUUID } from 'node:crypto'
import { writeFile } from 'node:fs/promises'

import { test as base, expect, type Page } from '@playwright/test'

import {
  GROUPHER_AUTH_SIGNED_IN_COOKIE,
  GROUPHER_AUTH_TOKEN_COOKIE,
} from '../../../../packages/contracts/src/auth'
import { exerciseApiToken } from '../../fixtures/api-token-lifecycle'
import { isolatedReads } from '../../fixtures/isolated-reads'
import { hub, seed, seedAs } from '../../fixtures/seed'

type Alias = 'owner' | 'only-mcp' | 'no-access' | 'platform-api-only'
type Prepared = {
  run: string
  workspace: string
  other: string
  findingsReady: boolean
  failed: boolean
  tokens: Map<Alias, string>
}
type Monitor = {
  open: (alias: Alias, path: string) => Promise<Page>
  workspace: string
  other: string
}

const test = base.extend<{ monitor: Monitor; workspaceSession: Monitor }, { prepared: Prepared }>({
  prepared: [
    // oxlint-disable-next-line no-empty-pattern -- Playwright要求显式空解构声明无额外worker依赖。
    async ({}, use) => {
      const supplied = process.env.MONITOR_E2E_RUN
      const run = supplied ?? `e2e-monitor-${randomUUID().slice(0, 10)}`
      if (!/^[a-z0-9][a-z0-9-]{0,63}$/.test(run)) throw new Error('Invalid Monitor seed run')
      const workspace =
        process.env.CI === 'true'
          ? new URL(process.env.E2E_WORKSPACE_URL!).origin
          : new URL(await hub('url', 'workspace')).origin
      const state: Prepared = {
        run,
        workspace,
        other: `monitor-${createHash('sha256').update(run).digest('hex').slice(0, 12)}-other`,
        findingsReady: Boolean(supplied),
        failed: false,
        tokens: new Map(),
      }
      let finished = false
      try {
        if (!supplied) {
          for (const alias of ['owner', 'only-mcp', 'no-access', 'platform-api-only'])
            await seed(run, 'user', 'create', '--alias', alias)
          await seed(run, 'user', 'grant', '--as', 'owner', '--community', 'home', '--role', 'lord')
          await seed(
            run,
            'user',
            'grant',
            '--as',
            'owner',
            '--scope',
            'global',
            '--permissions',
            'community.create,mcp.insights.read,mcp.insights.manage,logger.platform.read,api.monitor.platform.read',
          )
          const owner = (await seed<{ accessToken: string }>(run, 'user', 'login', '--as', 'owner'))
            .accessToken
          state.tokens.set('owner', owner)
          for (const alias of ['only-mcp', 'no-access', 'platform-api-only'] as const) {
            await seedAs(
              run,
              owner,
              'admin',
              'invite',
              '--community',
              'home',
              '--by',
              'owner',
              '--to',
              alias,
              '--key',
              `monitor-${alias}`,
              '--permissions',
              alias === 'only-mcp' ? 'mcp.community.read' : 'dashboard.theme.update',
            )
            const token = (await seed<{ accessToken: string }>(run, 'user', 'login', '--as', alias))
              .accessToken
            state.tokens.set(alias, token)
            await seedAs(
              run,
              token,
              'admin',
              'accept',
              '--as',
              alias,
              '--invite',
              `monitor-${alias}`,
            )
          }
          await seed(
            run,
            'user',
            'grant',
            '--as',
            'platform-api-only',
            '--scope',
            'global',
            '--permissions',
            'api.monitor.platform.read',
          )
          await seedAs(
            run,
            owner,
            'community',
            'create',
            '--owner',
            'owner',
            '--slug',
            state.other,
            '--title',
            'Monitor scope isolation',
          )
        }
        await use(state)
        finished = true
      } finally {
        if (!supplied && finished && !state.failed) {
          await seed(run, 'cleanup', 'run')
          await seed(run, 'cleanup', 'run', '--apply')
        }
      }
    },
    { scope: 'worker', timeout: 240_000 },
  ],
  monitor: async ({ workspaceSession, prepared }, use) => {
    if (!prepared.findingsReady) {
      await seed(prepared.run, 'case', 'monitor-v3', '--as', 'owner', '--community', 'home')
      prepared.findingsReady = true
    }
    await use(workspaceSession)
  },
  workspaceSession: async ({ browser, prepared }, use, testInfo) => {
    const contexts = [] as Awaited<ReturnType<typeof browser.newContext>>[]
    testInfo.annotations.push({ type: 'seed run', description: prepared.run })
    try {
      await use({
        workspace: prepared.workspace,
        other: prepared.other,
        open: async (alias, path) => {
          let token = prepared.tokens.get(alias)
          if (!token) {
            token = (
              await seed<{ accessToken: string }>(prepared.run, 'user', 'login', '--as', alias)
            ).accessToken
            prepared.tokens.set(alias, token)
          }
          const context = await browser.newContext({ colorScheme: 'light' })
          contexts.push(context)
          await context.addCookies([
            {
              name: GROUPHER_AUTH_TOKEN_COOKIE,
              value: token,
              url: prepared.workspace,
              httpOnly: true,
            },
            { name: GROUPHER_AUTH_SIGNED_IN_COOKIE, value: '1', url: prepared.workspace },
          ])
          const page = await context.newPage()
          await page.goto(`${prepared.workspace}${path}`)
          return page
        },
      })
    } finally {
      if (testInfo.status !== testInfo.expectedStatus) prepared.failed = true
      await Promise.all(contexts.map((context) => context.close()))
    }
  },
})

test(
  'Overview mounts independent authorized sources and does not leak community observations',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.overview' } },
  async ({ monitor }) => {
    const [owner, reader] = await isolatedReads(
      monitor.open('owner', '/home/monitoring?lang=en'),
      monitor.open('only-mcp', '/home/monitoring?lang=en'),
    )
    for (const name of ['Logs', 'MCP', 'API'])
      await expect(owner.getByRole('heading', { level: 2, name, exact: true })).toBeVisible()
    await expect(reader.getByRole('heading', { level: 2, name: 'MCP', exact: true })).toBeVisible()
    await expect(reader.getByRole('heading', { level: 2, name: 'Logs', exact: true })).toHaveCount(
      0,
    )
    await expect(reader.getByRole('heading', { level: 2, name: 'API', exact: true })).toHaveCount(0)
    await owner.goto(`${monitor.workspace}/${monitor.other}/monitoring/logs?lang=en&view=records`)
    await expect(owner.getByText('ticket_projection.failed', { exact: true })).toHaveCount(0)
    await expect(owner.getByRole('heading', { name: 'Logs', exact: true })).toBeVisible()
  },
)

test(
  'API requests keep transport, execution and three decisions separate through a single Drawer',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.api-record' } },
  async ({ monitor }) => {
    const page = await monitor.open('owner', '/home/monitoring/api?lang=en&view=records&status=200')
    const row = page.getByRole('button', { name: /HTTP 200 · Partially failed/ }).first()
    await expect(row).toBeVisible()
    await row.click()
    let dialog = page.getByRole('dialog')
    await expect(dialog).toHaveCount(1)
    await expect(dialog.getByText('Partially failed', { exact: true })).toBeVisible()
    await expect(
      dialog
        .getByText('Root fields', { exact: true })
        .locator('..')
        .getByText('3', { exact: true }),
    ).toBeVisible()
    const decisions = dialog.getByRole('button', {
      name: /^analysis\.web\.read · Decision ID \d+ · Allowed$/,
    })
    await expect(decisions).toHaveCount(3)
    const names = await decisions.evaluateAll((nodes) =>
      nodes.map((node) => node.getAttribute('aria-label')!),
    )
    const requestUrl = page.url()
    for (const name of names) {
      await dialog.getByRole('button', { name, exact: true }).click()
      dialog = page.getByRole('dialog')
      await expect(dialog).toHaveCount(1)
      await expect(dialog.getByText('Field authorization', { exact: true })).toBeVisible()
      await expect(dialog).toBeFocused()
      await page.goBack()
      await expect(page).toHaveURL(requestUrl)
      dialog = page.getByRole('dialog')
      await expect(dialog.getByRole('button', { name, exact: true })).toBeFocused()
    }
    const direct = page.url()
    await page.reload()
    await expect(page.getByRole('dialog')).toHaveCount(1)
    await expect(page).toHaveURL(direct)
    await page.keyboard.press('Escape')
    await expect(page.getByRole('dialog')).toHaveCount(0)
    await expect(page).toHaveURL(/status=200/)
  },
)

test(
  'Logs Finding drills through evidence to a record and returns without adding Drawer layers',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.finding-record' } },
  async ({ monitor }) => {
    const page = await monitor.open('owner', '/home/monitoring/logs?lang=en')
    await page
      .getByRole('button', { name: /Ticket projection failures/ })
      .first()
      .click()
    let dialog = page.getByRole('dialog')
    await expect(dialog.getByText('Some impact is unknown', { exact: false }).first()).toBeVisible()
    await dialog
      .getByRole('button', { name: /ticket_projection.failed/ })
      .first()
      .click()
    dialog = page.getByRole('dialog')
    await expect(dialog).toHaveCount(1)
    await expect(dialog.getByRole('button', { name: 'Copy Event ID', exact: true })).toBeVisible()
    const direct = page.url()
    await page.reload()
    await expect(
      page.getByRole('dialog').getByRole('button', { name: 'Copy Event ID', exact: true }),
    ).toBeVisible()
    await expect(page).toHaveURL(direct)
    await page.getByRole('dialog').getByRole('button', { name: 'Back', exact: true }).click()
    await expect(page.getByRole('dialog')).toHaveCount(1)
    await expect(page.getByRole('dialog').getByText('Evidence', { exact: true })).toBeVisible()
  },
)

test(
  'source denial is explicit and platform API reads do not require MCP permission',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.permissions' } },
  async ({ monitor }) => {
    const [denied, platform] = await isolatedReads(
      monitor.open('no-access', '/home/monitoring/api?lang=en'),
      monitor.open('platform-api-only', '/mcp-insights?view=api&lang=en'),
    )
    await expect(
      denied.getByText('You do not have access to this Workspace section', {
        exact: true,
      }),
    ).toBeVisible()
    await expect(denied.getByRole('button', { name: 'Records', exact: true })).toHaveCount(0)
    await expect(platform.getByRole('heading', { name: 'API', exact: true })).toBeVisible()
    await platform.getByRole('button', { name: 'Records', exact: true }).click()
    await expect(platform.getByText('HTTP requests', { exact: true }).first()).toBeVisible()
    await platform.goto(`${monitor.workspace}/home/monitoring/api?lang=en`)
    await expect(
      platform.getByText('You do not have access to this Workspace section', {
        exact: true,
      }),
    ).toBeVisible()
    await platform.goto(`${monitor.workspace}/mcp-insights?view=findings&lang=en`)
    await expect(
      platform.getByText('Platform MCP Insights access is required.', { exact: true }),
    ).toBeVisible()
  },
)

test(
  'all four monitoring pages remain readable in Chinese dark narrow layouts',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.narrow-locale' } },
  async ({ monitor }) => {
    const page = await monitor.open('owner', '/home/monitoring?lang=zh')
    await page.setViewportSize({ width: 390, height: 844 })
    await page.emulateMedia({ colorScheme: 'dark' })
    for (const [path, title] of [
      ['', '概览'],
      ['/logs', '日志'],
      ['/mcp', 'MCP'],
      ['/api', 'API'],
    ]) {
      await page.goto(`${monitor.workspace}/home/monitoring${path}?lang=zh`)
      await expect(page.getByRole('heading', { level: 3, name: title, exact: true })).toBeVisible()
      await expect(page.getByRole('navigation', { name: '运行监控', exact: true })).toBeVisible()
      expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(
        390,
      )
      await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
    }
  },
)

test(
  'MCP parameter evidence opens the real call and keeps parameter rejection separate from authorization',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.mcp-record' } },
  async ({ monitor }, testInfo) => {
    const page = await monitor.open('owner', '/home/monitoring/mcp?lang=en')
    await page
      .getByRole('button', { name: /analysis_trend_pages · Parameter errors/ })
      .first()
      .click()
    let dialog = page.getByRole('dialog')
    await dialog
      .getByRole('button', { name: /analysis_trend_pages/ })
      .first()
      .click()
    dialog = page.getByRole('dialog')
    await expect(dialog).toHaveCount(1)
    await expect(dialog.getByText('days', { exact: true })).toBeVisible()
    await expect(dialog.getByText('invalid_input', { exact: true })).toBeVisible()
    await expect(dialog.getByText('Rejected', { exact: true })).toBeVisible()
    await expect(dialog.getByText('parameter', { exact: true })).toBeVisible()
    await page.screenshot({ path: testInfo.outputPath('mcp-prototype-en-light.png') })
    const direct = page.url()
    await page.reload()
    await expect(page.getByRole('dialog').getByText('days', { exact: true })).toBeVisible()
    await expect(page).toHaveURL(direct)
    await page.getByRole('dialog').getByRole('button', { name: 'Back', exact: true }).click()
    await expect(page.getByRole('dialog').getByText('Evidence', { exact: true })).toBeVisible()
  },
)

test(
  'platform MCP keeps its existing product preview and manual disposition controls',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.platform-mcp' } },
  async ({ monitor }, testInfo) => {
    const listUrl = `${monitor.workspace}/mcp-insights?view=findings&lang=en&findingTool=analysis_trend_pages&findingStatus=ALL&history=true`
    const page = await monitor.open('owner', new URL(listUrl).pathname + new URL(listUrl).search)
    const listResponse = page.waitForResponse(
      (response) => response.request().postData()?.includes('query PlatformMcpFindings(') === true,
    )
    await page.reload()
    const list = (await (await listResponse).json()).data.pagedMcpFindings
    expect(typeof list.endCursor).toBe('string')
    let evidenceRequest: { url: string; body: Record<string, unknown> } | undefined
    page.on('request', (request) => {
      if (request.postData()?.includes('query PlatformMcpFindingEvidence('))
        evidenceRequest = { url: request.url(), body: request.postDataJSON() }
    })
    const detailResponse = page.waitForResponse(
      (response) => response.request().postData()?.includes('query PlatformMcpFinding(') === true,
    )
    await page
      .getByRole('link', { name: /analysis_trend_pages.*Parameter errors/ })
      .first()
      .click()
    const finding = (await (await detailResponse).json()).data.mcpFinding
    await page
      .getByRole('region', { name: 'Product link', exact: true })
      .getByRole('textbox', { name: 'Community slug', exact: true })
      .fill('home')
    const previewResponse = page.waitForResponse(
      (response) =>
        response.request().method() === 'POST' &&
        response.request().postData()?.includes('PreviewPlatformMcpFindingProductLink') === true,
    )
    await page.getByRole('button', { name: 'Preview', exact: true }).click()
    expect((await (await previewResponse).json()).errors).toBeUndefined()
    await expect(
      page.getByRole('button', { name: 'Confirm and submit', exact: true }),
    ).toBeVisible()
    await page.screenshot({ path: testInfo.outputPath('platform-mcp-preview.png') })
    if (finding.status === 'OPEN') {
      await expect(page.getByRole('combobox', { name: 'Status', exact: true })).toBeVisible()
      await expect(
        page.getByRole('textbox', { name: 'Decision release', exact: true }),
      ).toBeVisible()
      await expect(page.getByRole('button', { name: 'Update status', exact: true })).toBeVisible()
    } else
      await expect(page.getByRole('button', { name: 'Update status', exact: true })).toHaveCount(0)
    if (process.env.MONITOR_E2E_RESOLVE !== '1') return
    await expect.poll(() => Boolean(evidenceRequest)).toBe(true)
    const oldEvidence = evidenceRequest!
    let reopened = false
    if (finding.status !== 'OPEN') {
      await page.getByRole('link', { name: 'Evidence of recurrence', exact: true }).click()
      await expect(page.getByRole('button', { name: 'Reopen finding', exact: true })).toBeVisible()
      const reopening = page.waitForResponse(
        (response) =>
          response.request().postData()?.includes('mutation UpdatePlatformMcpFindingStatus(') ===
          true,
      )
      await page.getByRole('button', { name: 'Reopen finding', exact: true }).click()
      const reopenedPayload = await (await reopening).json()
      expect(reopenedPayload.errors).toBeUndefined()
      expect(reopenedPayload.data.updateMcpFindingStatus.status).toBe('OPEN')
      await expect(page.getByRole('combobox', { name: 'Status', exact: true })).toBeVisible()
      reopened = true
    }
    await page.getByRole('combobox', { name: 'Status', exact: true }).selectOption('RESOLVED')
    await page
      .getByRole('textbox', { name: 'Decision release', exact: true })
      .fill('monitor-v3-e2e-regression')
    const updated = page.waitForResponse(
      (response) =>
        response.request().postData()?.includes('mutation UpdatePlatformMcpFindingStatus(') ===
        true,
    )
    await page.getByRole('button', { name: 'Update status', exact: true }).click()
    const payload = await (await updated).json()
    expect(payload.errors).toBeUndefined()
    expect(payload.data.updateMcpFindingStatus.status).toBe('RESOLVED')
    const staleEvidence = await page.evaluate(async ({ url, body }) => {
      const response = await fetch(url, {
        method: 'POST',
        credentials: 'include',
        headers: { 'content-type': 'application/json', 'X-Groupher-CSRF': '1' },
        body: JSON.stringify(body),
      })
      return response.json()
    }, oldEvidence)
    expect(
      staleEvidence.errors.some(
        (error: { extensions?: { code?: string } }) =>
          error.extensions?.code === 'finding_snapshot_stale',
      ),
    ).toBe(true)
    const staleList = new URL(listUrl)
    staleList.searchParams.set('findingCursor', list.endCursor)
    await page.goto(staleList.toString())
    await expect(
      page.getByText('These results changed. Reload from the first page.', { exact: false }),
    ).toBeVisible()
    await page.screenshot({ path: testInfo.outputPath('platform-list-snapshot-stale.png') })
    await page.getByRole('button', { name: 'Retry', exact: true }).click()
    await expect(
      page.getByRole('link', { name: /analysis_trend_pages.*Resolved/ }).first(),
    ).toBeVisible()
    expect(new URL(page.url()).searchParams.has('findingCursor')).toBe(false)
    await writeFile(
      testInfo.outputPath('platform-disposition-evidence.json'),
      JSON.stringify(
        {
          findingId: finding.findingId,
          beforeVersion: finding.statusVersion,
          reopenedFromVerifiedRecurrence: reopened,
          after: payload.data.updateMcpFindingStatus,
          oldEvidenceRejected: true,
          actualOldListCursorRejectedAndRecovered: true,
        },
        null,
        2,
      ),
    )
  },
)

test(
  'a controlled API Summary network abort leaves Logs and MCP usable and retries against the real server',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.source-retry' } },
  async ({ monitor }, testInfo) => {
    const page = await monitor.open('owner', '/home/monitoring?lang=en')
    let blocked = true
    await page.route('**/graphql', async (route) => {
      if (blocked && route.request().postData()?.includes('query CommunityApiSummary('))
        await route.abort('failed')
      else await route.continue()
    })
    testInfo.annotations.push({
      type: 'fault-injection',
      description:
        'Only CommunityApiSummary requests are aborted; successful responses remain live.',
    })
    await page.reload()
    const api = page.getByRole('region', { name: 'API', exact: true })
    const retry = api.getByRole('button', {
      name: 'Monitoring results are unavailable. · Retry',
      exact: true,
    })
    await expect(retry).toBeVisible()
    for (const name of ['Logs', 'MCP'])
      await expect(
        page
          .getByRole('region', { name, exact: true })
          .getByRole('link', { name: /Active findings/ }),
      ).toBeVisible()
    await page.screenshot({
      path: testInfo.outputPath('api-summary-network-abort.png'),
      fullPage: true,
    })
    blocked = false
    await retry.click()
    await expect(api.getByRole('link', { name: /Active findings/ })).toBeVisible()
    await expect(retry).toHaveCount(0)
    await page.unroute('**/graphql')
  },
)

test(
  'expired attempts and stale successful evaluations remain explicit in GraphQL and the page',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.runtime-status' } },
  async ({ monitor, prepared }, testInfo) => {
    await seed(prepared.run, 'case', 'monitor-v3', '--as', 'owner', '--community', prepared.other)
    const page = await monitor.open('owner', `/${monitor.other}/monitoring?lang=en`)
    await expect(
      page.getByText('Evaluation deadline expired', { exact: false }).first(),
    ).toBeVisible()
    await expect(page.getByText('Evaluation out of date', { exact: true }).first()).toBeVisible()
    const [logsResponse, apiResponse] = await Promise.all([
      page.waitForResponse(
        (response) =>
          response.url().endsWith('/graphql') &&
          !!response.request().postData()?.includes('CommunityLogsSummary'),
      ),
      page.waitForResponse(
        (response) =>
          response.url().endsWith('/graphql') &&
          !!response.request().postData()?.includes('CommunityApiSummary'),
      ),
      page.reload(),
    ])
    expect(logsResponse.status()).toBe(200)
    expect(apiResponse.status()).toBe(200)
    const logs = await logsResponse.json()
    const api = await apiResponse.json()
    expect(logs.errors).toBeUndefined()
    expect(api.errors).toBeUndefined()
    const summaries = {
      data: {
        communityLogsSummary: { detectorRuns: logs.data.communityLogsSummary.detectorRuns },
        api: { detectorRuns: api.data.communityApiSummary.detectorRuns },
      },
    }
    expect(summaries.data.communityLogsSummary.detectorRuns).toContainEqual(
      expect.objectContaining({
        detector: 'command_pending',
        attemptStatus: 'succeeded',
        evaluationStatus: 'stale',
      }),
    )
    expect(summaries.data.api.detectorRuns).toContainEqual(
      expect.objectContaining({ detector: 'api_slow_request', attemptStatus: 'expired' }),
    )
    await writeFile(
      testInfo.outputPath('runtime-status.json'),
      JSON.stringify(summaries.data, null, 2),
    )
    await page.screenshot({ path: testInfo.outputPath('runtime-status.png'), fullPage: true })
  },
)

test(
  'Dash preserves the Monitor source and URL filters after navigation',
  { annotation: { type: 'e2e-key', description: 'workspace.monitor.settings-return' } },
  async ({ monitor }) => {
    const page = await monitor.open('owner', '/home/monitoring/api?lang=en&view=records&status=200')
    await expect(page.getByRole('heading', { name: 'API', exact: true })).toBeVisible()
    const tabs = page.getByRole('navigation', { name: 'Workspace', exact: true })
    const insights = tabs.getByRole('link', { name: 'Insights', exact: true })
    await expect(insights).toHaveAttribute('href', /\/home\/monitoring\/api\?.*status=200/)
    const original = page.url()
    await page.getByRole('link', { name: 'Dash', exact: true }).click()
    await expect(page).toHaveURL(/\/home\/settings(?:\?|$)/)
    await page.getByRole('link', { name: 'SEO', exact: true }).click()
    await expect(page).toHaveURL(/\/home\/seo(?:\?|$)/)
    await expect(tabs.getByRole('link', { name: 'Dash', exact: true })).toHaveAttribute(
      'href',
      /\/home\/seo(?:\?|$)/,
    )
    await tabs.getByRole('link', { name: 'Insights', exact: true }).click()
    await expect(page).toHaveURL(original)
    await expect(page.getByRole('heading', { name: 'API', exact: true })).toBeVisible()
    await page.reload()
    await expect(page).toHaveURL(original)
    await expect(page.getByRole('heading', { name: 'API', exact: true })).toBeVisible()
  },
)

test(
  'API and MCP expose independent community grant options',
  {
    annotation: { type: 'e2e-key', description: 'workspace.monitor.credential-options' },
  },
  async ({ workspaceSession }) => {
    const api = await workspaceSession.open('owner', '/home/third-part/api-tokens?lang=en')
    await expect(api.getByRole('checkbox', { name: 'Read website analytics' })).toBeVisible()
    await expect(api.getByRole('checkbox', { name: 'Read internal tickets' })).toBeVisible()

    const zh = await workspaceSession.open('owner', '/home/third-part/api-tokens?lang=zh')
    await expect(zh.getByRole('checkbox', { name: '读取网站分析数据' })).toBeVisible()
    await expect(zh.getByRole('checkbox', { name: '读取内部工单' })).toBeVisible()
    const mcp = await workspaceSession.open('owner', '/home/third-part/mcp-authorizations?lang=en')
    await mcp.getByText('Advanced', { exact: true }).click()
    await expect(mcp.getByText('Use a manual credential to run a local MCP server.')).toBeVisible()
    const create = mcp.getByRole('button', { name: 'Create', exact: true })
    await expect(async () => {
      if (!(await mcp.locator('input[name=name]').isVisible())) await create.click()
      await expect(mcp.locator('input[name=name]')).toBeVisible({ timeout: 2000 })
    }).toPass({ timeout: 15000 })
    await expect(mcp.getByRole('checkbox', { name: 'Read website analytics' })).toBeVisible()
    await expect(mcp.getByRole('checkbox', { name: 'Read internal tickets' })).toBeVisible()
  },
)

test(
  'API token lifecycle through the managed workspace',
  {
    annotation: { type: 'e2e-key', description: 'workspace.monitor.credential-lifecycle' },
  },
  async ({ workspaceSession, request }) => {
    const page = await workspaceSession.open('owner', '/home/third-part/api-tokens?lang=en')
    const root = process.env.CI === 'true' ? 'http://127.0.0.1:4001' : await hub('url', 'phoenix')
    await exerciseApiToken(page, request, new URL('/graphql', root).href)
  },
)
