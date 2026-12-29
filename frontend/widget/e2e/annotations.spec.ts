import { chromium, expect, test, type Page } from '@playwright/test'

const OVERLAY = 'groupher-widget-overlay'

type Draft = {
  key: string
  target: { type: 'post' | 'comment'; key: string }
  body: string
  annotations: Array<{
    id: string
    type: 'point' | 'region'
    identity: { pathname: string }
    note: string
    screenshot: { status: string; dataUrl?: string; missing?: number }
  }>
  attachments: Array<{ name: string; size: number }>
}

async function readDrafts(page: Page): Promise<Draft[]> {
  return page.evaluate(
    () =>
      new Promise<Draft[]>((resolve) => {
        const request = indexedDB.open('groupher-widget-drafts')
        request.onerror = () => resolve([])
        request.onsuccess = () => {
          const db = request.result
          if (!db.objectStoreNames.contains('drafts')) {
            resolve([])
            return
          }
          const all = db.transaction('drafts', 'readonly').objectStore('drafts').getAll()
          all.onerror = () => resolve([])
          all.onsuccess = () => resolve(all.result as Draft[])
        }
      }),
  )
}

async function draftByNote(page: Page, note: string) {
  const drafts = await readDrafts(page)
  return drafts.flatMap((draft) => draft.annotations).find((item) => item.note === note)
}

async function openPanel(page: Page, path = '/strict/clean') {
  if (path) await page.goto(path)
  await page.locator('button[aria-label="社区动态"]').click()
  await expect(page.locator('groupher-widget [data-body]')).toBeVisible()
}

async function startAnnotating(page: Page) {
  await page.getByRole('button', { name: '标注页面' }).click()
  await expect(page.locator(OVERLAY).locator('[data-tool="point"]')).toBeVisible()
  const list = page.locator(`${OVERLAY} [data-action="list"]`)
  if ((await list.getAttribute('aria-expanded')) === 'false') await list.click()
}

async function backToWidget(page: Page) {
  await page.locator(`${OVERLAY} [data-action="back"]`).click()
  await expect(page.locator('groupher-widget [data-body]')).toBeVisible()
}

async function saveNote(page: Page, note: string) {
  const popover = page.locator(`${OVERLAY} .popover`)
  await expect(popover).toBeVisible()
  await popover.locator('textarea').fill(note)
  await popover.locator('.save').click()
  await expect(popover).toHaveCount(0)
}

async function armTool(page: Page) {
  const tool = page.locator(`${OVERLAY} [data-tool="point"]`)
  if ((await tool.getAttribute('aria-pressed')) !== 'true') await tool.click()
}

async function createPoint(page: Page, testId: string, note: string) {
  await armTool(page)
  await page.locator(`[data-testid="${testId}"]`).click()
  await saveNote(page, note)
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: note })).toBeVisible()
}

async function drag(page: Page, from: { x: number; y: number }, to: { x: number; y: number }) {
  await page.mouse.move(from.x, from.y)
  await page.mouse.down()
  await page.mouse.move(to.x, to.y, { steps: 8 })
  await page.mouse.up()
}

async function createRegion(page: Page, note: string) {
  await armTool(page)
  const price = await page.locator('[data-testid="price-1001"]').boundingBox()
  const view = await page.locator('[data-testid="view-1001"]').boundingBox()
  if (!price || !view) throw new Error('order geometry missing')
  await drag(
    page,
    { x: price.x + price.width + 6, y: price.y + price.height / 2 },
    { x: view.x - 6, y: price.y + price.height / 2 + 18 },
  )
  await saveNote(page, note)
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: note })).toBeVisible()
}

async function dragFromText(page: Page, note: string) {
  await armTool(page)
  const lead = await page.locator('[data-testid="lead"]').boundingBox()
  if (!lead) throw new Error('lead geometry missing')
  await drag(
    page,
    { x: lead.x + 2, y: lead.y + lead.height / 2 },
    { x: lead.x + 210, y: lead.y + lead.height / 2 + 8 },
  )
  await saveNote(page, note)
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: note })).toBeVisible()
}

async function waitForShot(page: Page, note: string, status: string) {
  await expect
    .poll(async () => (await draftByNote(page, note))?.screenshot.status, { timeout: 10_000 })
    .toBe(status)
}

async function writes(page: Page): Promise<number> {
  const response = await page.request.get('/health')
  return (await response.json()).writes as number
}

test('clicks and drags over whitespace and text render and persist', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  await createPoint(page, 'price-1001', '元素：价格')
  await createRegion(page, '区域：空白')
  await dragFromText(page, '文字：说明')
  await expect(page.locator(`${OVERLAY} .box`)).toHaveCount(6)
  await backToWidget(page)

  await expect
    .poll(async () => (await readDrafts(page)).flatMap((draft) => draft.annotations).length)
    .toBe(3)
  const drafts = await readDrafts(page)
  const annotations = drafts.flatMap((draft) => draft.annotations)
  expect(annotations.map((item) => item.type).sort()).toEqual(['point', 'region', 'region'])
  expect(annotations.map((item) => item.identity.pathname)).toEqual(
    Array(3).fill(new URL(page.url()).pathname),
  )
  for (const note of ['元素：价格', '区域：空白', '文字：说明']) await waitForShot(page, note, 'ok')
  await page.screenshot({ path: '.playwright/e2e-three-kinds.png' })
})

test('region resize keeps the inner box and tolerance changes only the live box', async ({
  page,
}) => {
  await openPanel(page)
  await startAnnotating(page)
  await createRegion(page, '区域：容差')

  await page.locator(`${OVERLAY} .row`).filter({ hasText: '区域：容差' }).click()
  const box = page
    .locator(`${OVERLAY} .box`)
    .filter({ has: page.getByRole('button', { name: '区域：容差', exact: true }) })
  await expect(box).toBeVisible()
  const before = await box.getAttribute('style')
  await expect(page.locator(`${OVERLAY} .handle`)).toHaveCount(0)
  await page.keyboard.press('Escape')
  await page.getByRole('button', { name: '标注设置' }).click()
  await page.getByLabel('手动调整截图范围').check()
  await page.getByRole('button', { name: '完成', exact: true }).click()
  await box.locator('.badge').click()
  const handle = page.locator(`${OVERLAY} .handle[data-edge="se"]`)
  const grip = await handle.boundingBox()
  if (!grip) throw new Error('resize handle missing')
  await drag(page, { x: grip.x + 5, y: grip.y + 5 }, { x: grip.x + 35, y: grip.y + 25 })
  await expect
    .poll(async () => {
      const final = await handle.boundingBox()
      return final && [Math.round(final.x - grip.x), Math.round(final.y - grip.y)]
    })
    .toEqual([30, 20])
  const after = await box.getAttribute('style')
  expect(after).toBe(before)

  await expect
    .poll(async () =>
      Math.round(await box.evaluate((element) => element.getBoundingClientRect().width)),
    )
    .toBe(28)
  await page.evaluate(() => (window as any).__fixture.setGap(48))
  await expect
    .poll(async () =>
      Math.round(await box.evaluate((element) => element.getBoundingClientRect().width)),
    )
    .toBe(28)
  await page.evaluate(() => (window as any).__fixture.setGap(49))
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: '区域：容差' })).toContainText(
    '历史预览',
  )
  await expect(page.locator(`${OVERLAY} .box`)).toHaveCount(3)
  await waitForShot(page, '区域：容差', 'ok')
  await page.screenshot({ path: '.playwright/e2e-region-tolerance.png' })
})

test('identity survives reorder and falls back to history when it is missing', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  await createPoint(page, 'price-1001', '元素：订单 1001')

  const box = page
    .locator(`${OVERLAY} .box`)
    .filter({ has: page.getByRole('button', { name: '元素：订单 1001', exact: true }) })
  const before = await box.boundingBox()
  await page.evaluate(() => (window as any).__fixture.reorder())
  await expect.poll(async () => (await box.boundingBox())?.y ?? 0).not.toBe(before?.y)
  await expect(
    page.locator(`${OVERLAY} .row`).filter({ hasText: '元素：订单 1001' }),
  ).toContainText('元素')

  await page.evaluate(() => (window as any).__fixture.missingIdentity(true))
  await expect(
    page.locator(`${OVERLAY} .row`).filter({ hasText: '元素：订单 1001' }),
  ).toContainText('历史预览')
  await expect(page.locator(`${OVERLAY} .box`)).toHaveCount(0)
  await waitForShot(page, '元素：订单 1001', 'ok')
  const historyRow = page.locator(`${OVERLAY} .row`).filter({ hasText: '元素：订单 1001' })
  await historyRow.focus()
  await page.keyboard.press('Enter')
  await expect(page.locator(`${OVERLAY} [data-history-close]`)).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(historyRow).toBeFocused()

  await page.evaluate(() => (window as any).__fixture.missingIdentity(false))
  await expect(
    page.locator(`${OVERLAY} .row`).filter({ hasText: '元素：订单 1001' }),
  ).toContainText('元素')
  await expect(page.locator(`${OVERLAY} .box`)).toHaveCount(4)
  await page.screenshot({ path: '.playwright/e2e-identity.png' })
})

test('Post composer uses Community categories and preserves visibility at narrow widths', async ({
  page,
}) => {
  await openPanel(page, '/strict/clean')
  const composer = page.locator('.composer')
  const choices = composer.getByRole('radio')
  await expect(choices).toHaveCount(3)
  const categories = [
    ['idea', '需求'],
    ['bug', '故障'],
    ['discussion', '讨论'],
  ]
  for (const [value, label] of categories) {
    await expect(composer.getByRole('radio', { name: label, exact: true })).toHaveValue(value)
    await expect(
      composer.locator('.category-tab').filter({ hasText: label }).locator('svg'),
    ).toBeVisible()
  }
  const audience = composer.getByRole('combobox', { name: '帖子可见范围' })
  await expect(audience).toHaveValue('public')
  await expect(page.locator('.header-tools .resize, .header-tools [data-close]')).toHaveCount(0)
  await choices.first().focus()
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('ArrowRight')
  await expect(choices.nth(2)).toBeChecked()
  await page.keyboard.press('Tab')
  const more = composer.getByRole('combobox', { name: '更多分类' })
  await expect(more).toBeFocused()
  await more.selectOption('qa')
  await expect(more).toHaveValue('qa')
  await more.selectOption('other')
  await audience.selectOption('admins_only')
  await page.locator('[data-body]').fill('这里的截图需要团队协助排查。')
  await page.reload()
  await openPanel(page, '')
  await expect(more).toHaveValue('other')
  await expect(audience).toHaveValue('admins_only')
  await composer.screenshot({ path: '.playwright/post-composer-desktop.png' })
  await page.setViewportSize({ width: 320, height: 700 })
  await expect(audience).toBeVisible()
  expect(await composer.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true)
  const options = composer.locator('.composer-options')
  expect(await options.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true)
  const firstChoice = await choices.first().boundingBox()
  const visibility = await audience.boundingBox()
  expect(firstChoice && visibility && Math.abs(firstChoice.y - visibility.y)).toBeLessThan(3)
  await composer.screenshot({ path: '.playwright/post-composer-narrow.png' })
  const emptyHeight = await composer.evaluate((el) => el.clientHeight)
  await page.locator('[data-files]').setInputFiles({
    name: 'details.txt',
    mimeType: 'text/plain',
    buffer: Buffer.from('details'),
  })
  await expect(composer.locator('.draft-item')).toBeVisible()
  expect(await composer.evaluate((el) => el.clientHeight)).toBeGreaterThan(emptyHeight)
  await composer.screenshot({ path: '.playwright/post-composer-attachment.png' })
})

test('draft survives SPA navigation and reload without business writes', async ({ page }) => {
  await openPanel(page, '/strict/clean')
  const before = await writes(page)
  await page.locator('[data-body]').fill('第一阶段草稿')
  await page.getByRole('radio', { name: '故障', exact: true }).check()
  await page.locator('[data-files]').setInputFiles({
    name: 'evidence.txt',
    mimeType: 'text/plain',
    buffer: Buffer.from('evidence'),
  })
  await startAnnotating(page)
  await createPoint(page, 'price-1001', '草稿里的标注')
  await backToWidget(page)
  await expect(page.locator('[data-body]')).toHaveValue('第一阶段草稿')

  await page.locator('.preview').click()
  await expect(page.locator('[data-preview]')).toContainText('第一阶段草稿')
  await expect(page.locator('[data-preview]')).toContainText('evidence.txt')
  await page.locator('.preview-back').click()

  await page.evaluate(() => (window as any).__fixture.navigate('/strict/checkout'))
  await expect(page).toHaveURL(/\/strict\/checkout/)
  await expect(page.locator('[data-body]')).toHaveValue('第一阶段草稿')

  await page.reload()
  await openPanel(page, '')
  await expect(page.locator('[data-body]')).toHaveValue('第一阶段草稿')
  await expect(page.getByRole('radio', { name: '故障', exact: true })).toBeChecked()
  await expect(page.locator('groupher-widget .draft-item')).toHaveCount(2)
  expect(await writes(page)).toBe(before)
  await page.screenshot({ path: '.playwright/e2e-draft-restore.png' })

  await expect(page.getByRole('group', { name: '反馈目标' })).toHaveCount(0)
  await expect(page.locator('[data-body]')).toHaveCSS('resize', 'none')
})

test('home post body is required', async ({ page }) => {
  await openPanel(page)
  await page.locator('.preview').click()
  await expect(page.locator('.composer-error')).toContainText('请填写帖子正文。')
  await expect(page.locator('[data-preview]')).toHaveCount(0)

  await startAnnotating(page)
  await createPoint(page, 'price-1001', '空正文的标注')
  await backToWidget(page)
  await page.locator('.preview').click()
  await expect(page.locator('.composer-error')).toContainText('请填写帖子正文。')

  await page.locator('[data-body]').fill('帖子正文')
  await page.locator('.preview').click()
  await expect(page.locator('[data-preview]')).toBeVisible()
  await page.locator('.preview-back').click()

  await page.screenshot({ path: '.playwright/e2e-validation.png' })
})

test('capture success, failure and removal stay local', async ({ page }) => {
  await openPanel(page)
  const hostBefore = await page.evaluate(() => (window as any).__hostBusinessCalls ?? 0)
  const requests: string[] = []
  page.on('request', (request) => {
    if (request.method() !== 'GET') requests.push(`${request.method()} ${request.url()}`)
  })
  await startAnnotating(page)
  await createPoint(page, 'price-1001', '截图成功')
  await waitForShot(page, '截图成功', 'ok')
  expect(requests).toEqual([])
  expect(await page.evaluate(() => (window as any).__hostBusinessCalls ?? 0)).toBe(hostBefore)

  const second = await page.context().newPage()
  await second.addInitScript(() => {
    window.__GROUPHER_WIDGET_DISABLE_CAPTURE__ = true
  })
  await openPanel(second)
  await startAnnotating(second)
  await createPoint(second, 'price-1001', '截图失败')
  await waitForShot(second, '截图失败', 'failed')
  await backToWidget(second)
  await expect(
    second.locator('groupher-widget .draft-item').filter({ hasText: '无截图' }),
  ).toBeVisible()
  await second.locator('[data-body]').fill('失败后仍可预览')
  await second.locator('.preview').click()
  await expect(second.locator('[data-preview]')).toBeVisible()

  const third = await page.context().newPage()
  await third.addInitScript(() => {
    window.__GROUPHER_WIDGET_CAPTURE_DELAY__ = 600
  })
  await openPanel(third)
  await startAnnotating(third)
  await createPoint(third, 'price-1001', '截图取消')
  await backToWidget(third)
  const item = third
    .locator('groupher-widget .draft-item')
    .filter({ has: third.getByRole('button', { name: '查看截图：截图取消' }) })
  await item.getByRole('button', { name: '移除' }).click()
  await third.waitForTimeout(900)
  expect(
    (await readDrafts(third))
      .flatMap((draft) => draft.annotations)
      .filter((item) => item.note === '截图取消'),
  ).toHaveLength(0)
  await second.close()
  await third.close()
})

test('toolbar drags, filters authors and CSP isolates the asset origin', async ({ page }) => {
  const cspResponse = await page.request.get('/strict/clean')
  const policy = cspResponse.headers()['content-security-policy'] ?? ''
  expect(policy).toMatch(/script-src 'self' http:\/\/127\.0\.0\.1:43172/)
  expect(policy).not.toMatch(/script-src[^;]*'unsafe-inline'/)

  const assetRequests: string[] = []
  const violations: string[] = []
  page.on('request', (request) => {
    if (request.url().startsWith('http://127.0.0.1:43172/')) assetRequests.push(request.url())
  })
  page.on('console', (message) => {
    if (message.type() === 'error' && /Content Security Policy|Refused to/i.test(message.text())) {
      violations.push(message.text())
    }
  })

  await openPanel(page, '/strict/cart')
  await startAnnotating(page)
  const rows = page.locator(`${OVERLAY} .row`)
  const boxes = page.locator(`${OVERLAY} .box`)
  await expect(rows).toHaveCount(3)
  await expect(boxes).toHaveCount(3)
  expect(assetRequests.some((url) => /widget-runtime/.test(url))).toBeTruthy()
  expect(violations).toEqual([])

  const toolbar = page.locator(`${OVERLAY} .toolbar`)
  const before = await toolbar.boundingBox()
  const grip = await page.locator(`${OVERLAY} .grip`).boundingBox()
  if (!before || !grip) throw new Error('toolbar geometry missing')
  await drag(
    page,
    { x: grip.x + grip.width / 2, y: grip.y + grip.height / 2 },
    { x: grip.x + grip.width / 2 - 72, y: grip.y + grip.height / 2 + 26 },
  )
  await expect
    .poll(async () => (await toolbar.boundingBox())?.x ?? before.x)
    .toBeLessThan(before.x - 20)

  await page.locator(`${OVERLAY} [data-author="author-alice"]`).click()
  await expect(rows).toHaveCount(2)
  await expect(boxes).toHaveCount(2)
  await page.locator(`${OVERLAY} [data-action="visibility"]`).click()
  await expect(boxes).toHaveCount(0)
  await page.locator(`${OVERLAY} [data-action="visibility"]`).click()
  await expect(boxes).toHaveCount(2)
  await page.locator(`${OVERLAY} [data-author="author-alice"]`).click()
  await expect(rows).toHaveCount(3)
  await expect(boxes).toHaveCount(3)
})

test('partial screenshots keep missing-resource metadata', async ({ page }) => {
  await openPanel(page, '/strict/cart')
  await startAnnotating(page)
  await createPoint(page, 'no-cors-image', '目标图片不可读')
  await waitForShot(page, '目标图片不可读', 'failed')
  expect((await draftByNote(page, '目标图片不可读'))?.screenshot.dataUrl).toBeUndefined()
  await page
    .getByText('读取受限（CORS 拒绝）')
    .evaluate((el) => el.setAttribute('data-testid', 'caption'))
  await createPoint(page, 'caption', '截图矩阵')
  await waitForShot(page, '截图矩阵', 'partial')
  const annotation = await draftByNote(page, '截图矩阵')
  expect(annotation?.screenshot.dataUrl).toMatch(/^data:image\/png/)
  expect(annotation?.screenshot.missing ?? 0).toBeGreaterThan(0)
  await backToWidget(page)
  await page.locator('[data-body]').fill('矩阵预览')
  await page.locator('.preview').click()
  await expect(page.locator('[data-preview]')).toBeVisible()
})

test('marking a host button does not activate it', async ({ page }) => {
  await openPanel(page)
  const before = await page.evaluate(() => (window as any).__hostBusinessCalls ?? 0)
  await startAnnotating(page)
  await page.locator('[data-action="buy"]').click()
  await saveNote(page, '按钮只选取')
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: '按钮只选取' })).toBeVisible()
  expect(await page.evaluate(() => (window as any).__hostBusinessCalls ?? 0)).toBe(before)
  await backToWidget(page)
  await page.locator('[data-action="buy"]').click()
  await expect
    .poll(() => page.evaluate(() => (window as any).__hostBusinessCalls ?? 0))
    .toBe(before + 1)
})

test('tabs isolate drafts and storage failure stays in memory', async ({ page }) => {
  await openPanel(page)
  await page.locator('groupher-widget [data-body]').fill('第一个标签页')
  const second = await page.context().newPage()
  await openPanel(second)
  await second.locator('groupher-widget [data-body]').fill('第二个标签页')
  await expect(page.locator('groupher-widget [data-body]')).toHaveValue('第一个标签页')
  await expect
    .poll(async () => (await readDrafts(second)).some((draft) => draft.body === '第二个标签页'))
    .toBe(true)
  await second.reload()
  await openPanel(second, '')
  await expect(second.locator('groupher-widget [data-body]')).toHaveValue('第二个标签页')

  const failed = await page.context().newPage()
  await failed.addInitScript(() => {
    Object.defineProperty(window, 'indexedDB', {
      configurable: true,
      value: {
        open() {
          throw new Error('indexedDB blocked for test')
        },
      },
    })
  })
  await failed.route('**/api/widget/graphql?*', async (route) => {
    const response = await route.fetch()
    const json = await response.json()
    const content = json.data?.widgetBootstrap?.content
    if (content) content.items = [{ id: 'post', innerId: 17, title: 'Checkout' }]
    await route.fulfill({ response, json })
  })
  await openPanel(failed)
  await expect(failed.locator('groupher-widget .storage-note')).toBeVisible()
  await failed.locator('groupher-widget [data-body]').fill('内存草稿')
  await failed.locator('groupher-widget .preview').click()
  await expect(failed.locator('groupher-widget [data-preview]')).toBeVisible()

  await failed.getByRole('button', { name: '返回编辑' }).click()
  await failed.getByRole('button', { name: '回复', exact: true }).click()
  await expect(failed.locator('[data-body]')).toHaveValue('')
  await failed.locator('[data-body]').fill('内存回复草稿')
  await failed.getByRole('button', { name: '返回发帖' }).click()
  await expect(failed.locator('[data-body]')).toHaveValue('内存草稿')

  await second.close()
  await failed.close()
})

test('a popup with copied session storage preserves the original tab draft', async ({ page }) => {
  await openPanel(page)
  await page.locator('groupher-widget [data-body]').fill('原标签页草稿')
  await expect
    .poll(async () => (await readDrafts(page)).some((d) => d.body === '原标签页草稿'))
    .toBe(true)
  const opened = page.waitForEvent('popup')
  await page.evaluate(() => window.open(location.href, '_blank'))
  const popup = await opened
  await openPanel(popup, '')
  await expect(popup.locator('groupher-widget [data-body]')).toHaveValue('')
  await popup.locator('groupher-widget [data-body]').fill('弹出标签页草稿')
  await expect
    .poll(async () => (await readDrafts(popup)).map((d) => d.body).sort())
    .toEqual(['原标签页草稿', '弹出标签页草稿'].sort())
  await page.reload()
  await openPanel(page, '')
  await expect(page.locator('groupher-widget [data-body]')).toHaveValue('原标签页草稿')
  await popup.close()
})

test('reports a failed IndexedDB write and keeps the draft usable', async ({ page }) => {
  await page.addInitScript(() => {
    IDBObjectStore.prototype.put = function () {
      this.transaction.abort()
      throw new DOMException('Storage full', 'QuotaExceededError')
    }
  })
  await openPanel(page)
  const draft = page.locator('groupher-widget [data-body]')
  await draft.fill('暂存草稿')
  await expect(page.locator('groupher-widget .storage-note')).toBeVisible()
  await expect(draft).toHaveValue('暂存草稿')
})

test('settings clear only annotations and retain the draft', async ({ page }) => {
  await openPanel(page, '/strict/cart')
  await page.locator('[data-body]').fill('保留正文')
  await page.getByRole('radio', { name: '讨论', exact: true }).check()
  await page
    .locator('[data-files]')
    .setInputFiles({ name: 'keep.txt', mimeType: 'text/plain', buffer: Buffer.from('keep') })
  await startAnnotating(page)
  await createPoint(page, 'price-1001', '设置检查')
  await page.locator(`${OVERLAY} [data-action="settings"]`).click()
  await expect(page.locator(`${OVERLAY} .settings`)).toContainText('页面 key')
  await expect(page.locator(`${OVERLAY} .settings`)).toContainText('shop/cart')
  await page.locator(`${OVERLAY} .settings [data-clear]`).click()
  await expect(page.locator(`${OVERLAY} .row`)).toHaveCount(3)
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: '设置检查' })).toHaveCount(0)
  await expect(page.locator(`${OVERLAY} .box`)).toHaveCount(3)
  await backToWidget(page)
  await expect(page.locator('[data-body]')).toHaveValue('保留正文')
  await expect(page.getByRole('radio', { name: '讨论', exact: true })).toBeChecked()
  await expect(page.locator('.draft-item')).toContainText('keep.txt')
})

test('annotation works after scrolling to the long-page tail', async ({ page }) => {
  await openPanel(page, '/strict/clean')
  await page.locator('[data-testid="tail"]').scrollIntoViewIfNeeded()
  const scrollBefore = await page.evaluate(() => window.scrollY)
  expect(scrollBefore).toBeGreaterThan(100)
  await page.getByRole('button', { name: '标注页面' }).click()
  await page.locator('[data-testid="tail"]').click()
  await saveNote(page, '长页尾部')
  await page.locator(`${OVERLAY} [data-action="list"]`).click()
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: '长页尾部' })).toBeVisible()
  await expect.poll(() => page.evaluate(() => window.scrollY)).toBe(scrollBefore)
  await waitForShot(page, '长页尾部', 'ok')
})

test('saved marker, closed list, right toolbar and Escape from viewing', async ({ page }) => {
  await openPanel(page)
  await page.getByRole('button', { name: '标注页面' }).click()
  const overlay = page.locator(OVERLAY)
  await expect(overlay.locator('.list')).toBeHidden()
  const toolbar = await overlay.getByRole('toolbar').boundingBox()
  expect(Math.round(toolbar!.x + toolbar!.width / 2)).toBe(page.viewportSize()!.width - 48)
  await page.locator('[data-testid="price-1001"]').click()
  await saveNote(page, '核对编号')
  const badge = overlay.getByRole('button', { name: '核对编号', exact: true })
  await expect(badge).toHaveText(/^\d+$/)
  await page.keyboard.press('Escape')
  await expect(badge).toBeVisible()
  await badge.click()
  await expect(overlay.locator('textarea')).toHaveValue('核对编号')
  await page.keyboard.press('Escape')
  await expect(badge).toBeVisible()
  await expect(badge).toBeFocused()
  const listButton = overlay.getByRole('button', { name: '标注评论' })
  await listButton.focus()
  await page.keyboard.press('Enter')
  const rows = overlay.locator('.row')
  const row = rows.filter({ hasText: '核对编号' })
  await expect(rows.first()).toBeFocused()
  for (let i = 1; i < (await rows.count()); i++) await page.keyboard.press('Tab')
  await expect(row).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(overlay.getByRole('textbox', { name: '标注短评' })).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(row).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(listButton).toBeFocused()
  await overlay.locator('[data-action="visibility"]').click()
  await page.keyboard.press('Escape')
  await expect(badge).toHaveCount(0)
  await backToWidget(page)
  await expect(page.getByRole('button', { name: '标注页面' })).toBeFocused()
  await expect(page.locator('.draft-item')).not.toContainText('核对编号')
  const thumbnail = page.getByRole('button', { name: '查看截图：核对编号' })
  await thumbnail.focus()
  await page.keyboard.press('Enter')
  await expect(page.getByRole('button', { name: '关闭截图' })).toBeFocused()
  await expect(page.locator('.preview-body')).toHaveText('核对编号')
  await page.keyboard.press('Escape')
  await expect(thumbnail).toBeFocused()
  await page.getByRole('textbox', { name: '反馈内容' }).fill('检查预览返回编辑时的焦点')
  const preview = page.getByRole('button', { name: '预览反馈' })
  await preview.focus()
  await page.keyboard.press('Enter')
  await expect(page.getByRole('button', { name: '返回编辑' })).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(preview).toBeFocused()
})

test('point snapshot keeps the pixels from selection through scrolling and saving', async ({
  page,
}) => {
  await page.addInitScript(() => {
    window.__GROUPHER_WIDGET_CAPTURE_DELAY__ = 400
  })
  await openPanel(page)
  await startAnnotating(page)
  const target = page.locator('[data-testid="price-1001"]')
  const point = await target.evaluate((el) => {
    customElements.define(
      'capture-swatch',
      class extends HTMLElement {
        constructor() {
          super()
          const counter = document.body.dataset
          counter.swatchCount = String(Number(counter.swatchCount ?? 0) + 1)
          const face = document.createElement('div')
          Object.assign(face.style, {
            width: '100%',
            height: '100%',
            background: 'rgb(211, 61, 73)',
          })
          this.attachShadow({ mode: 'open' }).append(face)
        }
      },
    )
    const swatch = document.createElement('capture-swatch')
    swatch.id = 'capture-colour'
    Object.assign(swatch.style, {
      position: 'absolute',
      left: '200px',
      top: '180px',
      width: '60px',
      height: '60px',
      backgroundColor: 'white',
      zIndex: '10',
    })
    el.parentElement!.append(swatch)
    const rect = swatch.getBoundingClientRect()
    return { x: rect.left + 30, y: rect.top + 30 }
  })
  await page.mouse.click(point.x, point.y)
  await expect(page.locator(`${OVERLAY} textarea`)).toBeVisible()
  await page.evaluate(() => {
    ;(
      document.getElementById('capture-colour')!.shadowRoot!.firstElementChild as HTMLElement
    ).style.backgroundColor = 'blue'
    window.scrollBy(0, 120)
  })
  await saveNote(page, '选取瞬间')
  await waitForShot(page, '选取瞬间', 'ok')
  const shot = (await draftByNote(page, '选取瞬间'))!.screenshot
  const centerPixel = (dataUrl: string) =>
    page.evaluate(async (url) => {
      const img = new Image()
      img.src = url
      await img.decode()
      const canvas = document.createElement('canvas')
      canvas.width = img.width
      canvas.height = img.height
      const ctx = canvas.getContext('2d')!
      ctx.drawImage(img, 0, 0)
      return Array.from(ctx.getImageData(img.width / 2, img.height / 2, 1, 1).data)
    }, dataUrl)
  expect(await centerPixel(shot.dataUrl!)).toEqual([211, 61, 73, 255])
  expect(await page.locator('body').getAttribute('data-swatch-count')).toBe('1')
  await backToWidget(page)
  await page.locator('.draft-open').last().click()
  await page.getByRole('button', { name: '遮盖截图区域' }).click()
  const bounds = await page.locator('.screenshot-preview img').boundingBox()
  if (!bounds) throw new Error('Missing crop')
  await drag(
    page,
    { x: bounds.x + bounds.width * 0.25, y: bounds.y + bounds.height * 0.25 },
    { x: bounds.x + bounds.width * 0.75, y: bounds.y + bounds.height * 0.75 },
  )
  await expect
    .poll(async () => centerPixel((await draftByNote(page, '选取瞬间'))!.screenshot.dataUrl!))
    .toEqual([0, 0, 0, 255])
})

test('nested scrolling keeps visible row pixels in the screenshot', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  const point = await page.getByTestId('order-1001').evaluate((order) => {
    const scroller = document.createElement('div')
    scroller.style.cssText = 'width:100px;height:60px;overflow:auto'
    const first = document.createElement('div')
    first.style.cssText = 'height:60px;background:blue'
    const second = document.createElement('div')
    second.style.cssText = 'height:60px;background:rgb(211, 61, 73)'
    scroller.append(first, second)
    order.prepend(scroller)
    scroller.scrollTop = 60
    const rect = second.getBoundingClientRect()
    return { x: rect.left + 30, y: rect.top + 30 }
  })
  await page.mouse.click(point.x, point.y)
  await saveNote(page, '滚动容器第二行')
  await waitForShot(page, '滚动容器第二行', 'ok')
  const shot = (await draftByNote(page, '滚动容器第二行'))!.screenshot
  const pixel = await page.evaluate(async (url) => {
    const img = new Image()
    img.src = url
    await img.decode()
    const canvas = document.createElement('canvas')
    canvas.width = img.width
    canvas.height = img.height
    const ctx = canvas.getContext('2d')!
    ctx.drawImage(img, 0, 0)
    return Array.from(ctx.getImageData(img.width / 2, img.height / 2, 1, 1).data)
  }, shot.dataUrl!)
  expect(pixel).toEqual([211, 61, 73, 255])
})

test('region goes to history when its DOM state changes', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  const order = page.getByTestId('order-1001')
  await order.evaluate((el) => el.setAttribute('data-groupher-state-key', 'state:original'))
  await createRegion(page, '检查区域状态')
  const badge = page.locator(OVERLAY).getByRole('button', { name: '检查区域状态', exact: true })
  await expect(badge).toBeVisible()
  await order.evaluate((el) => el.setAttribute('data-groupher-state-key', 'state:changed'))
  await expect(badge).toHaveCount(0)
  await expect(page.locator(`${OVERLAY} .row`).filter({ hasText: '检查区域状态' })).toContainText(
    '历史预览',
  )
})

test('duplicate and removed business objects keep their comments in history', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  await createPoint(page, 'price-1001', '核对订单金额')
  const order = page.getByTestId('order-1001')
  const badge = page.locator(OVERLAY).getByRole('button', { name: '核对订单金额', exact: true })
  await expect(badge).toBeVisible()
  await order.evaluate((el) => el.after(el.cloneNode(true)))
  await expect(badge).toHaveCount(0)
  await order.last().evaluate((el) => el.remove())
  await expect(badge).toBeVisible()
  await order.evaluate((el) => el.remove())
  await expect(badge).toHaveCount(0)
  await page.locator(`${OVERLAY} .row`).filter({ hasText: '核对订单金额' }).click()
  await expect(page.locator(`${OVERLAY} .history-preview`)).toBeVisible()
})

test('reopened comment supports cancel, save and delete', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  await createPoint(page, 'price-1001', '原评论')
  const overlay = page.locator(OVERLAY)
  const badge = overlay.locator('.badge').last()
  await badge.click()
  await overlay.locator('textarea').fill('未保存')
  await overlay.getByRole('button', { name: '取消', exact: true }).click()
  await badge.click()
  await expect(overlay.locator('textarea')).toHaveValue('原评论')
  await overlay.locator('textarea').fill('已修改')
  await overlay.getByRole('button', { name: '保存', exact: true }).click()
  await expect(badge).toHaveAccessibleName('已修改')
  await badge.click()
  await overlay.getByRole('button', { name: '删除标注' }).click()
  await expect(overlay.locator('.badge')).toHaveCount(3)
  await expect.poll(() => draftByNote(page, '已修改')).toBeUndefined()
})

test('explicit publication reuses its command after a lost response and clears only on receipt', async ({
  page,
}) => {
  const commands: string[] = []
  const attempts: { initialKey: string; secret: string; issuedAt: number }[] = []
  let issued = 0
  let uploads = 0
  await page.route('**/api/widgets/*/uploads', (route) =>
    route.fulfill({
      json: {
        endpoint: new URL(route.request().url()).origin,
        capability: 'cap',
        uploadRef: 'ref',
      },
    }),
  )
  await page.route(/\/uploads$/, (route) => {
    if (route.request().url().includes('/api/widgets/')) return route.fallback()
    return route.fulfill({
      json: {
        result: {
          upload: { url: new URL('/upload-file', route.request().url()).href, headers: {} },
        },
      },
    })
  })
  await page.route('**/upload-file', (route) => {
    uploads++
    expect(route.request().postDataBuffer()?.toString()).toBe('attachment bytes')
    return route.fulfill({ status: 200, body: '' })
  })
  await page.route('**/uploads/ref/finalize', (route) => route.fulfill({ json: { ok: true } }))
  await page.route('**/session/issue', async (route) => {
    attempts.push(route.request().postDataJSON())
    if (attempts.length === 1) return route.fulfill({ status: 503 })
    issued++
    await route.fulfill({
      json: {
        sessionId: 'session',
        partitionKey: 'partition',
        generation: 0,
        accessToken: 'posting',
        captureEnvironment: true,
        urlQueryAllowlist: ['variant'],
        bodyLength: { min: 10, max: 20000 },
        expiresIn: 300,
      },
    })
  })
  await page.route('**/api/content/publish?*', async (route) => {
    const payload = route.request().postDataJSON()
    expect(payload.environment).toEqual({
      browser: 'chrome',
      os: expect.any(String),
      width: 1280,
      height: 900,
      appVersion: '2.4.1',
    })
    expect(payload.path).toBe('/strict/clean?variant=red&variant=blue')
    expect(route.request().headers().referer ?? '').not.toContain('private')
    expect(payload.body).toBe('Checkout feedback')
    expect(payload.category).toBe('qa')
    expect(payload.visibility).toBe('admins_only')
    expect(payload.attachments).toEqual([{ uploadRef: 'ref', visibility: 'admins_only' }])
    commands.push(payload.commandId)
    if (commands.length === 1) return route.abort('failed')
    await route.fulfill({ json: { commandId: payload.commandId, articleId: 'post' } })
  })
  await openPanel(page, '/strict/clean?variant=red&private=discard&variant=blue#ignore')
  await page.locator('[data-body]').fill('Checkout feedback')
  await page.locator('[data-files]').setInputFiles({
    name: 'checkout.txt',
    mimeType: 'text/plain',
    buffer: Buffer.from('attachment bytes'),
  })
  await page.getByRole('combobox', { name: '更多分类' }).selectOption('qa')
  await page.getByLabel('帖子可见范围').selectOption('admins_only')
  await page.getByRole('button', { name: '预览反馈' }).click()
  await page.getByLabel('checkout.txt可见范围').selectOption('admins_only')
  await page.getByRole('button', { name: '返回编辑' }).click()
  await page.reload()
  await openPanel(page, '')
  await page.getByRole('button', { name: '预览反馈' }).click()
  await expect(page.getByLabel('checkout.txt可见范围')).toHaveValue('admins_only')
  await page
    .locator('script[data-widget-id]')
    .first()
    .evaluate((el) => el.setAttribute('data-app-version', '2.4.1'))
  expect(issued).toBe(0)
  const send = page.getByRole('button', { name: '发送到社区' })
  await send.click()
  await expect(page.getByText('投稿身份暂不可用，请稍后重试。')).toBeVisible()
  await page.clock.setFixedTime(new Date(Date.now() + 360000))
  await send.click()
  await expect.poll(() => commands.length).toBe(1)
  expect(attempts[1]).toEqual({ ...attempts[0], issuedAt: attempts[1].issuedAt })
  expect(attempts[1].issuedAt - attempts[0].issuedAt).toBeGreaterThan(300)
  await page.getByRole('button', { name: '返回编辑' }).click()
  await expect(page.locator('[data-body]')).not.toBeEditable()
  await expect(page.locator('[data-files]')).toBeDisabled()
  await expect(page.locator('[data-annotate]')).toBeDisabled()
  await expect(page.locator('.draft-remove')).toHaveCount(0)
  await page.getByRole('button', { name: '预览反馈' }).click()
  await expect(page.getByLabel('checkout.txt可见范围')).toBeDisabled()
  await expect(send).toBeEnabled()
  await send.click()
  await expect(page.locator('[data-body]')).toHaveValue('')
  expect(uploads).toBe(1)
  expect(issued).toBe(1)
  expect(commands).toEqual([commands[0], commands[0]])
})

test('replies from a specific post and preserves the home draft', async ({ page }) => {
  await page.route('**/api/widget/graphql?*', async (route) => {
    if (route.request().method() !== 'POST') return route.continue()
    const upstream = await route.fetch()
    const json = await upstream.json()
    const content = json.data?.widgetBootstrap?.content
    if (content)
      content.items = [
        {
          id: 'post',
          innerId: 17,
          title: 'Checkout',
          summary: null,
          url: null,
          publishedAt: null,
          group: null,
          depth: null,
        },
      ]
    return route.fulfill({ response: upstream, json })
  })
  await page.route('**/session/issue', (route) =>
    route.fulfill({
      json: {
        sessionId: 'session',
        partitionKey: 'partition',
        generation: 0,
        accessToken: 'token',
        bodyLength: { min: 10, max: 20000 },
        expiresIn: 300,
      },
    }),
  )
  await page.route('**/session/rotate', (route) =>
    route.fulfill({
      json: {
        sessionId: 'session',
        partitionKey: 'partition',
        generation: 1,
        accessToken: 'renewed',
        bodyLength: { min: 10, max: 20000 },
        expiresIn: 300,
      },
    }),
  )
  await page.route('**/api/content/publish?*', async (route) => {
    const payload = route.request().postDataJSON()
    expect(payload.postInnerId).toBe(17)
    expect(payload.body).toBe('Checkout reply')
    expect(payload).not.toHaveProperty('category')
    expect(payload).not.toHaveProperty('visibility')
    return route.fulfill({
      json: { commandId: payload.commandId, articleId: 'post', commentInnerId: 8 },
    })
  })
  await openPanel(page)
  await page.locator('[data-body]').fill('Unsent home post')
  await page.getByRole('button', { name: '回复', exact: true }).click()
  await expect(page.locator('[data-body]')).toHaveValue('')
  await page.locator('[data-body]').fill('短回复')
  await page.route('**/api/widgets/*/locator/account', (route) => {
    expect(route.request().postDataJSON()).toEqual({ postInnerId: 17 })
    return route.fulfill({ json: { post_inner_id: 17, items: [] } })
  })
  await page.getByRole('button', { name: '查看页面标注' }).click()
  await expect(
    page.locator(OVERLAY).getByText('当前页面还没有标注。点击标注工具开始。'),
  ).toBeVisible()
  await page.locator(OVERLAY).getByRole('button', { name: '返回 Widget' }).click()
  await expect(page.locator('[data-body]')).toHaveValue('短回复')
  await page.getByRole('button', { name: '预览反馈' }).click()
  await page.getByRole('button', { name: '发送到社区' }).click()
  await expect(page.getByText('回复正文至少需要 10 个字符。')).toBeVisible()
  await page.getByRole('button', { name: '返回编辑' }).click()
  await expect(page.locator('[data-body]')).toHaveValue('短回复')
  await page.locator('[data-body]').fill('Checkout reply')
  await page.reload()
  await openPanel(page, '')
  await expect(page.locator('[data-body]')).toHaveValue('Checkout reply')
  await page.getByRole('button', { name: '预览反馈' }).click()
  await page.getByRole('button', { name: '发送到社区' }).click()
  await expect(page.getByText('回复已提交。')).toBeVisible()
  await page.getByRole('button', { name: '返回发帖' }).click()
  await expect(page.locator('[data-body]')).toHaveValue('')
  const drafts = await readDrafts(page)
  expect(drafts.find((draft) => draft.body === 'Unsent home post')?.key).toContain('|unsigned|')
  expect(drafts.find((draft) => draft.target.key === 'comment:17')?.key).toContain(':partition|')
})

test('revocation isolates the previous anonymous draft and its pending command', async ({
  page,
}) => {
  let issued = 0
  let revoked = 0
  const commands: string[] = []
  await page.route('**/session/issue', (route) => {
    issued++
    return route.fulfill({
      json: {
        sessionId: 'session-' + issued,
        partitionKey: 'partition-' + issued,
        generation: 0,
        accessToken: 'token-' + issued,
        bodyLength: { min: 10, max: 20000 },
        expiresIn: 300,
      },
    })
  })
  await page.route('**/session/revoke', (route) => {
    expect(route.request().postDataJSON().sessionId).toBe('session-1')
    return ++revoked === 1 ? route.abort('failed') : route.fulfill({ json: { revoked: true } })
  })
  await page.route('**/api/content/publish?*', (route) => {
    const payload = route.request().postDataJSON()
    commands.push(payload.commandId)
    if (issued === 1) return route.abort('failed')
    expect(payload.body).toBe('新身份草稿中的反馈正文')
    return route.fulfill({ json: { commandId: payload.commandId, articleId: 'post-2' } })
  })
  await openPanel(page)
  await page.locator('[data-body]').fill('原身份草稿中的反馈正文')
  await page.getByRole('button', { name: '预览反馈' }).click()
  await page.getByRole('button', { name: '发送到社区' }).click()
  await page.getByRole('button', { name: '返回编辑' }).click()
  const revoke = page.getByRole('button', { name: '清除匿名投稿身份' })
  await revoke.click()
  await expect(page.getByText('清除未确认，请重试。')).toBeVisible()
  await expect(page.locator('[data-body]')).toHaveValue('原身份草稿中的反馈正文')
  await revoke.click()
  await expect(page.locator('[data-body]')).toHaveValue('')
  await page.locator('[data-body]').fill('新身份草稿中的反馈正文')
  await page.getByRole('button', { name: '预览反馈' }).click()
  await page.getByRole('button', { name: '发送到社区' }).click()
  await expect(page.getByText('帖子已提交。')).toBeVisible()
  expect(issued).toBe(2)
  expect(new Set(commands).size).toBe(2)
  const retained = (await readDrafts(page)).find((draft) => draft.body === '原身份草稿中的反馈正文')
  expect(retained?.key).toContain(':partition-1|')
  expect(retained).toMatchObject({ pendingPost: { commandId: commands[0] } })
})

test('a stale tab cannot issue a replacement credential to replay a pending command', async ({
  page,
}) => {
  let issued = 0
  let submitted = 0
  await page.route('**/session/issue', (route) => {
    issued++
    return route.fulfill({
      json: {
        sessionId: 'first',
        partitionKey: 'first-author',
        generation: 0,
        accessToken: 'first',
        bodyLength: { min: 10, max: 20000 },
        expiresIn: 300,
      },
    })
  })
  await page.route('**/api/content/publish?*', (route) => {
    submitted++
    return route.abort('failed')
  })
  await openPanel(page)
  await page.locator('[data-body]').fill('这份反馈草稿只属于原作者')
  await page.getByRole('button', { name: '预览反馈' }).click()
  const send = page.getByRole('button', { name: '发送到社区' })
  await send.click()
  await expect.poll(() => submitted).toBe(1)
  await page.evaluate(
    () =>
      new Promise<void>((resolve, reject) => {
        const request = indexedDB.open('groupher-widget-posting')
        request.onsuccess = () => {
          const tx = request.result.transaction('sessions', 'readwrite')
          tx.objectStore('sessions').clear()
          tx.oncomplete = () => {
            request.result.close()
            resolve()
          }
          tx.onabort = () => reject(tx.error)
        }
      }),
  )
  await send.click()
  await expect(page.getByText('投稿身份已更换，原投稿未重试。')).toBeVisible()
  expect([issued, submitted]).toEqual([1, 1])
  await page.reload()
  await openPanel(page, '')
  await expect(page.locator('[data-body]')).toHaveValue('')
  expect(
    (await readDrafts(page)).find((draft) => draft.body === '这份反馈草稿只属于原作者')?.key,
  ).toContain(':first-author|')
})

test('attachment limits preserve the saved draft and expired blobs are reclaimed', async ({
  page,
}) => {
  await openPanel(page)
  const body = page.locator('groupher-widget [data-body]')
  await body.fill('保留已保存的附件')
  const attach = (files: Array<[string, number]>) =>
    page.locator('input[data-files]').evaluate((element: HTMLInputElement, files) => {
      const transfer = new DataTransfer()
      for (const [name, size] of files) transfer.items.add(new File([new Uint8Array(size)], name))
      element.files = transfer.files
      element.dispatchEvent(new Event('change', { bubbles: true }))
    }, files)
  const limit = 10 * 1024 * 1024
  await attach([
    ['a.bin', limit],
    ['b.bin', limit],
  ])
  await expect.poll(async () => (await readDrafts(page))[0]?.attachments.length).toBe(2)
  await attach([['oversize.bin', limit + 1]])
  await expect(page.getByRole('alert')).toContainText('10 MiB')
  await attach([['c.bin', limit]])
  await expect(page.getByRole('alert')).toContainText('30 MiB')
  await attach([['almost-full.bin', limit - 2048]])
  await expect(page.getByRole('alert')).toHaveCount(0)
  await body.fill('x'.repeat(4096))
  await expect(page.getByRole('alert')).toContainText('30 MiB')
  await expect(body).toHaveValue('保留已保存的附件')
  await page.reload()
  await openPanel(page, '')
  await expect(body).toHaveValue('保留已保存的附件')
  expect((await readDrafts(page))[0].attachments.map((file) => file.name)).toEqual([
    'a.bin',
    'b.bin',
    'almost-full.bin',
  ])
  const key = (await readDrafts(page))[0].key
  await page.evaluate(
    (key) =>
      new Promise<void>((resolve, reject) => {
        const open = indexedDB.open('groupher-widget-drafts')
        open.onerror = () => reject(open.error)
        open.onsuccess = () => {
          const db = open.result
          const tx = db.transaction('drafts', 'readwrite')
          const store = tx.objectStore('drafts')
          const get = store.get(key)
          get.onsuccess = () => {
            const draft = get.result
            const recent = key + '|recent'
            store.put({ ...draft, key: recent, attachments: [], updatedAt: Date.now() }, recent)
            store.put({ ...draft, updatedAt: Date.now() - 7 * 86400000 }, key)
          }
          tx.onabort = () => reject(tx.error)
          tx.oncomplete = () => {
            db.close()
            resolve()
          }
        }
      }),
    key,
  )
  await page.reload()
  await openPanel(page, '')
  await expect(body).toHaveValue('')
  const drafts = await readDrafts(page)
  expect(drafts.some((draft) => draft.key === key && draft.attachments.length > 0)).toBe(false)
  expect(drafts.some((draft) => draft.key === key + '|recent')).toBe(true)
})

async function checkRegionPixels(page: Page, dpr: number) {
  await openPanel(page)
  await startAnnotating(page)
  await armTool(page)
  await page.evaluate(() => {
    const target = document.createElement('div')
    Object.assign(target.style, {
      position: 'absolute',
      left: '200px',
      top: '185px',
      display: 'flex',
      gap: '28px',
      background: 'rgb(31, 41, 51)',
      zIndex: '10',
    })
    for (const [text, color] of [
      ['¥100', 'rgb(211, 61, 73)'],
      ['购买', 'rgb(44, 155, 78)'],
    ]) {
      const cell = document.createElement('span')
      cell.textContent = text
      Object.assign(cell.style, { width: '60px', height: '35px', background: color })
      target.append(cell)
    }
    document.body.append(target)
  })
  await drag(page, { x: 260, y: 190 }, { x: 288, y: 212 })
  await saveNote(page, '检查价格和按钮间距')
  await waitForShot(page, '检查价格和按钮间距', 'ok')
  const shot = (await draftByNote(page, '检查价格和按钮间距'))!.screenshot
  const result = await page.evaluate(async (shot) => {
    const image = new Image()
    image.src = shot.dataUrl!
    await image.decode()
    const canvas = document.createElement('canvas')
    canvas.width = image.width
    canvas.height = image.height
    const ctx = canvas.getContext('2d')!
    ctx.drawImage(image, 0, 0)
    const inner = shot as typeof shot & {
      inner: { x: number; y: number; width: number; height: number }
      width: number
      height: number
    }
    const x = inner.inner.x * image.width
    const y = (inner.inner.y + inner.inner.height * 0.6) * image.height
    const w = inner.inner.width * image.width
    const pixels = [x - 5 * devicePixelRatio, x + w / 2, x + w + 5 * devicePixelRatio].map((left) =>
      Array.from(ctx.getImageData(left, y, 1, 1).data),
    )
    return { pixels, bitmap: [image.width, image.height], css: [inner.width, inner.height], w }
  }, shot)
  expect(result.bitmap).toEqual(result.css.map((v) => Math.round(v * dpr)))
  expect(result.w).toBeCloseTo(28 * dpr, 0)
  expect(result.pixels).toEqual([
    [211, 61, 73, 255],
    [31, 41, 51, 255],
    [44, 155, 78, 255],
  ])
}

for (const dpr of [1, 1.5, 2]) {
  test.describe('截图 DPR ' + dpr, () => {
    test.use({ deviceScaleFactor: dpr })
    test('keeps the selected price and adjacent button aligned in the bitmap', async ({ page }) => {
      await checkRegionPixels(page, dpr)
    })
  })
}

test('keeps the selected region aligned at native Chrome page zoom', async ({ baseURL }) => {
  const context = await chromium.launchPersistentContext('', {
    executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH,
    baseURL,
    viewport: null,
    args: ['--window-size=1280,900'],
  })
  try {
    const settings = await context.newPage()
    await settings.goto('chrome://settings/appearance')
    const page = await context.newPage()
    await page.goto(baseURL!)
    const initial = await page.evaluate(() => window.devicePixelRatio)
    await settings.evaluate(() => {
      const browser = window as unknown as {
        chrome: { settingsPrivate: { setDefaultZoom(value: number): void } }
      }
      browser.chrome.settingsPrivate.setDefaultZoom(1.25)
    })
    await expect
      .poll(() => page.evaluate(() => window.devicePixelRatio))
      .toBeCloseTo(initial * 1.25)
    await checkRegionPixels(page, initial * 1.25)
  } finally {
    await context.close()
  }
})

test('captures the visible nested scroll position, sticky header and fixed panel', async ({
  page,
}) => {
  await openPanel(page)
  await startAnnotating(page)
  await armTool(page)
  await page.evaluate(() => {
    const panel = document.createElement('div')
    panel.style.cssText =
      'position:fixed;top:240px;left:400px;width:160px;height:90px;overflow:auto;z-index:100;background:#fff'
    const strip = (height: number, background: string) => {
      const div = document.createElement('div')
      Object.assign(div.style, { height: height + 'px', background })
      panel.append(div)
      return div
    }
    const header = strip(20, '#bb2222')
    Object.assign(header.style, { position: 'sticky', top: '0', zIndex: '1' })
    strip(100, '#aaaaaa')
    strip(100, '#227744')
    strip(100, '#4444aa')
    document.body.append(panel)
    panel.scrollTop = 110
    document.body.style.minHeight = '200vh'
    window.scrollTo(0, 150)
    if (panel.scrollTop !== 110 || window.scrollY !== 150) throw new Error('滚动现场未就绪')
  })
  await page.mouse.click(470, 280)
  await saveNote(page, '滚动后的固定面板')
  await waitForShot(page, '滚动后的固定面板', 'ok')
  const shot = (await draftByNote(page, '滚动后的固定面板'))!.screenshot
  const pixels = await page.evaluate(async (url) => {
    const image = new Image()
    image.src = url
    await image.decode()
    const canvas = document.createElement('canvas')
    canvas.width = image.width
    canvas.height = image.height
    const ctx = canvas.getContext('2d')!
    ctx.drawImage(image, 0, 0)
    return [-30, 0, 40].map((dy) =>
      Array.from(ctx.getImageData(image.width / 2, image.height / 2 + dy, 1, 1).data),
    )
  }, shot.dataUrl!)
  expect(pixels).toEqual([
    [187, 34, 34, 255],
    [34, 119, 68, 255],
    [34, 119, 68, 255],
  ])
})

test('freezes the playing video, canvas and open tooltip at selection time', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  await armTool(page)
  await page.evaluate(async () => {
    const panel = document.createElement('div')
    panel.style.cssText = 'display:flex;position:fixed;top:240px;left:400px;z-index:100'
    const video = document.createElement('video')
    video.muted = true
    const canvas = document.createElement('canvas')
    canvas.width = canvas.height = 40
    const ctx = canvas.getContext('2d')!
    ctx.fillStyle = '#ee4411'
    ctx.fillRect(0, 0, 40, 40)
    const stream = canvas.captureStream(0)
    video.srcObject = stream
    const tip = document.createElement('span')
    tip.setAttribute('role', 'tooltip')
    tip.style.background = '#5555bb'
    for (const el of [canvas, video, tip]) {
      Object.assign(el.style, { width: '40px', height: '40px' })
      panel.append(el)
    }
    document.body.append(panel)
    const frame = new Promise<void>((resolve) => video.requestVideoFrameCallback(() => resolve()))
    const play = video.play()
    ;(stream.getVideoTracks()[0] as CanvasCaptureMediaStreamTrack).requestFrame()
    await Promise.all([play, frame])
  })
  await page.mouse.click(460, 260)
  await expect(page.locator(OVERLAY + ' textarea')).toBeVisible()
  await page.evaluate(() => {
    document.querySelector('[role="tooltip"]')?.remove()
    const canvas = document.querySelector('video')!.previousElementSibling as HTMLCanvasElement
    canvas.getContext('2d')!.clearRect(0, 0, 40, 40)
  })
  await saveNote(page, '现场媒体')
  await waitForShot(page, '现场媒体', 'ok')
  const shot = (await draftByNote(page, '现场媒体'))!.screenshot
  const pixels = await page.evaluate(async (url) => {
    const image = new Image()
    image.src = url
    await image.decode()
    const canvas = document.createElement('canvas')
    canvas.width = image.width
    canvas.height = image.height
    const ctx = canvas.getContext('2d')!
    ctx.drawImage(image, 0, 0)
    return [-40, 0, 40].map((dx) =>
      Array.from(ctx.getImageData(image.width / 2 + dx, image.height / 2, 1, 1).data),
    )
  }, shot.dataUrl!)
  for (const [index, color] of [
    [0, [238, 68, 17]],
    [1, [238, 68, 17]],
    [2, [85, 85, 187]],
  ] as const) {
    for (const [channel, value] of color.entries())
      expect(Math.abs(pixels[index][channel] - value)).toBeLessThanOrEqual(3)
  }
})

test('distinguishes a loaded host font from the visible system fallback', async ({ page }) => {
  await openPanel(page)
  await startAnnotating(page)
  const states = await page.evaluate(async () => {
    const statuses = []
    for (const [i, path] of ['allowed', 'denied'].entries()) {
      const family = 'WidgetMatrix' + i
      const font = new FontFace(family, 'url(http://127.0.0.1:43172/font/' + path + '.ttf)')
      document.fonts.add(font)
      await font.load().catch(() => {})
      statuses.push(font.status)
      const sample = document.createElement('span')
      sample.textContent = 'AAAA'
      sample.dataset.testid = 'font-' + path
      sample.style.cssText = `position:fixed;left:320px;top:${180 + 240 * i}px;z-index:100;font:24px ${family},monospace;background:white;color:black`
      document.body.append(sample)
    }
    return statuses
  })
  expect(states).toEqual(['loaded', 'error'])
  await createPoint(page, 'font-allowed', '宿主字形')
  await waitForShot(page, '宿主字形', 'failed')
  await createPoint(page, 'font-denied', '系统回退字形')
  await waitForShot(page, '系统回退字形', 'ok')
  const shot = (await draftByNote(page, '系统回退字形'))!.screenshot
  const darkPixels = await page.evaluate(async (url) => {
    const image = new Image()
    image.src = url
    await image.decode()
    const ctx = document.createElement('canvas').getContext('2d')!
    ctx.drawImage(image, -image.width / 2 + 30, -image.height / 2 + 12)
    const data = ctx.getImageData(0, 0, 60, 24).data
    let count = 0
    for (let i = 0; i < data.length; i += 4) if (data[i] < 40 && data[i + 3] === 255) count++
    return count
  }, shot.dataUrl!)
  expect(darkPixels).toBeGreaterThan(40)
})

test('marks a cross-origin frame boundary without activating or copying its contents', async ({
  page,
}) => {
  await openPanel(page, '/strict/cart')
  await startAnnotating(page)
  await armTool(page)
  const frame = page.getByTestId('frame')
  await frame.scrollIntoViewIfNeeded()
  const bounds = await frame.boundingBox()
  if (!bounds) throw new Error('嵌入页面不可见')
  await page.mouse.click(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2)
  await saveNote(page, '嵌入区域')
  await waitForShot(page, '嵌入区域', 'failed')
  const mark = await draftByNote(page, '嵌入区域')
  expect(mark?.screenshot.dataUrl).toBeUndefined()
  expect((mark as typeof mark & { target: { selector: string } }).target.selector).toContain(
    'frame',
  )
})

test('resolves a same-origin frame anchor and falls back when its target disappears', async ({
  page,
}) => {
  await openPanel(page)
  await startAnnotating(page)
  await armTool(page)
  await page.evaluate(() => {
    const frame = document.createElement('iframe')
    frame.id = 'embedded-order'
    frame.style.cssText =
      'position:fixed;left:350px;top:200px;width:240px;height:100px;border:0;z-index:100'
    document.body.append(frame)
    const doc = frame.contentDocument!
    const button = doc.createElement('button')
    button.id = 'order-total'
    button.textContent = '核对金额'
    button.style.cssText = 'width:100px;height:50px'
    doc.body.append(button)
    button.onclick = () => {
      throw new Error('宿主按钮不应被触发')
    }
  })
  await page.mouse.click(390, 225)
  await saveNote(page, '同源内页总价')
  await waitForShot(page, '同源内页总价', 'failed')
  const mark = (await draftByNote(page, '同源内页总价')) as unknown as {
    target: { selector: string; boundaries: unknown[] }
  }
  expect(mark.target.selector).toBe('#order-total')
  expect(mark.target.boundaries).toEqual([
    { boundary: 'frame', selector: '#embedded-order', pathname: 'blank' },
  ])
  const badge = page.locator(OVERLAY).getByRole('button', { name: '同源内页总价', exact: true })
  await expect(badge).toBeVisible()
  await page.evaluate(() => {
    const frame = document.querySelector<HTMLIFrameElement>('#embedded-order')!
    frame.contentDocument!.getElementById('order-total')!.remove()
  })
  await expect(badge).toHaveCount(0)
  await expect(page.locator(OVERLAY + ' .row').filter({ hasText: '同源内页总价' })).toContainText(
    '历史预览',
  )
})

test('uses the signed-in Groupher author and keeps a failed command isolated after logout', async ({
  page,
}) => {
  let signedIn = true
  let anonymousIssues = 0
  let sends = 0
  const commands: string[] = []
  await page.route('**/session/account', (route) =>
    route.fulfill(
      signedIn
        ? {
            json: {
              login: 'widget-author',
              accessToken: route.request().postDataJSON().issue ? 'account.proof' : undefined,
              expiresIn: 300,
              bodyLength: { min: 1, max: 20000 },
            },
          }
        : { status: 204 },
    ),
  )
  await page.route('**/session/issue', (route) => {
    anonymousIssues++
    return route.abort()
  })
  await page.route('**/api/content/publish?*', (route) => {
    expect(route.request().postDataJSON()).not.toHaveProperty('environment')
    expect(route.request().headers().authorization).toBe('Bearer account.proof')
    sends++
    commands.push(route.request().postDataJSON().commandId)
    return route.abort()
  })
  await openPanel(page)
  await page.locator('[data-body]').fill('注册作者应使用既有账号发帖')
  await page.getByRole('button', { name: '预览反馈' }).click()
  const send = page.getByRole('button', { name: '发送到社区' })
  await send.click()
  await expect.poll(() => sends).toBe(1)
  await expect(send).toBeEnabled()
  signedIn = false
  await send.click()
  await expect(page.getByRole('status').filter({ hasText: '账号已退出' })).toBeVisible()
  expect(sends).toBe(1)
  expect(anonymousIssues).toBe(0)
  await page.reload()
  await openPanel(page, '')
  await expect(page.locator('[data-body]')).toHaveValue('')
  signedIn = true
  await page.reload()
  await openPanel(page, '')
  await expect(page.locator('[data-body]')).toHaveValue('注册作者应使用既有账号发帖')
  await expect(page.getByRole('button', { name: '清除匿名投稿身份' })).toHaveCount(0)
  await page.getByRole('button', { name: '预览反馈' }).click()
  await send.click()
  await expect.poll(() => sends).toBe(2)
  expect(commands[0]).toBe(commands[1])
  expect(anonymousIssues).toBe(0)
})

test('switching accounts before the first send preserves the original author’s draft', async ({
  page,
}) => {
  let login = 'first-author'
  let writes = 0
  await page.route('**/session/account', (route) =>
    route.fulfill({
      json: {
        login,
        accessToken: route.request().postDataJSON().issue ? 'account.' + login : undefined,
        expiresIn: 300,
        bodyLength: { min: 1, max: 20000 },
      },
    }),
  )
  await page.route('**/api/content/publish?*', (route) => {
    writes++
    return route.abort()
  })
  await openPanel(page)
  const body = page.locator('[data-body]')
  const text = '这篇尚未发送的反馈属于第一个账号'
  await body.fill(text)
  await page.getByRole('button', { name: '预览反馈' }).click()
  login = 'second-author'
  await page.getByRole('button', { name: '发送到社区' }).click()
  await expect(page.getByRole('status').filter({ hasText: '投稿身份已更换' })).toBeVisible()
  expect(writes).toBe(0)
  await page.reload()
  await openPanel(page, '')
  await expect(body).toHaveValue('')
  login = 'first-author'
  await page.reload()
  await openPanel(page, '')
  await expect(body).toHaveValue(text)
})

function publishedDiscussion(item: {
  note: string
  anchor: Record<string, unknown>
  id?: string
  image_available?: boolean
}) {
  return {
    post_inner_id: 1,
    items: [
      {
        ...item,
        id: item.id ?? 'published',
        selected: true,
        origin: 'http://127.0.0.1:43171',
        author: { number: 1, opaque_author_key: 'thread-author' },
        comment_inner_id: null,
        locator: 'image',
        speech_url: 'https://community.example/home/post/1',
      },
    ],
  }
}

test('opens a Community locator directly in viewing mode on the capture page', async ({ page }) => {
  const root = publishedDiscussion({
    id: 'published',
    note: '核对价格',
    anchor: {
      type: 'point',
      pageKey: 'shop/cart',
      pathname: '/strict/clean',
      businessObjectKey: 'order:1001',
      selector: '[data-testid="price-1001"]',
      point: { x: 0.5, y: 0.5 },
      viewport: { left: 0, top: 0, width: 1, height: 1 },
      scroll: { x: 0, y: 0 },
    },
  })
  const reply = {
    ...root.items[0],
    selected: false,
    anchor: null,
    origin: null,
    comment_inner_id: 3,
    note: '回复里的标注',
    speech_url: 'https://community.example/home/post/1#comment-3',
  }
  await page.route('**/api/widgets/*/locator/account', (route) =>
    route.fulfill({
      json: { ...root, items: [...root.items, reply] },
    }),
  )
  await page.goto('/strict/clean#groupher-annotation=test')
  await expect(page.locator(OVERLAY + ' .box.active')).toBeVisible()
  const overlay = page.locator(OVERLAY)
  await expect(overlay.locator('.count')).toHaveText('2')
  await expect(overlay.locator('.avatar')).toHaveCount(1)
  await expect(overlay.getByRole('link', { name: '查看所属帖子' })).toHaveAttribute(
    'href',
    root.items[0].speech_url,
  )
  await overlay.getByRole('button', { name: '标注评论' }).click()
  await overlay.locator('.row').filter({ hasText: reply.note }).click()
  await expect(overlay.getByRole('link', { name: '查看所属回复' })).toHaveAttribute(
    'href',
    reply.speech_url,
  )
  expect(new URL(page.url()).hash).toBe('')
})

test('keeps the published note readable when its target has disappeared', async ({ page }) => {
  await page.route('**/api/widgets/*/locator/account', (route) =>
    route.fulfill({
      json: publishedDiscussion({
        id: 'removed-target',
        note: '已移除的商品',
        anchor: {
          type: 'point',
          pageKey: 'shop/cart',
          pathname: '/strict/clean',
          businessObjectKey: 'order:1001',
          selector: '[data-testid="removed-product"]',
          point: { x: 0.5, y: 0.5 },
          viewport: { left: 0, top: 0, width: 1, height: 1 },
          scroll: { x: 0, y: 0 },
        },
      }),
    }),
  )
  await page.goto('/strict/clean#groupher-annotation=missing')
  const history = page.locator(OVERLAY + ' .history-preview')
  await expect(history.getByText('已移除的商品')).toBeVisible()
  await expect(history.getByText('历史截图不可用')).toBeVisible()
  await expect(history.getByText('显示上次截图', { exact: false })).toHaveCount(0)
  await expect(page.locator(OVERLAY + ' .box.active')).toHaveCount(0)
})

test('reports an expired locator without entering marking mode', async ({ page }) => {
  await page.route('**/api/widgets/*/locator/account', (route) => route.fulfill({ status: 404 }))
  await page.goto('/strict/clean#groupher-annotation=expired')
  await expect(page.getByRole('alert').filter({ hasText: '无法在当前页面定位标注' })).toBeVisible()
  await expect(page.locator(OVERLAY)).toHaveCount(0)
  expect(new URL(page.url()).hash).toBe('')
})

test('loads an authorized historical image when the published target is gone', async ({ page }) => {
  let imageRequests = 0
  await page.route('**/api/widgets/*/locator/account', (route) => {
    if (route.request().postDataJSON().image) {
      imageRequests++
      return route.fulfill({
        contentType: 'image/png',
        body: Buffer.from(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC',
          'base64',
        ),
      })
    }
    return route.fulfill({
      json: publishedDiscussion({
        image_available: true,
        note: '原始画面',
        anchor: {
          type: 'point',
          pageKey: 'shop/cart',
          pathname: '/strict/clean',
          selector: '#removed',
          businessObjectKey: 'order:1001',
          point: { x: 0.5, y: 0.5 },
          viewport: { left: 0, top: 0, width: 1, height: 1 },
          scroll: { x: 0, y: 0 },
        },
      }),
    })
  })
  await page.goto('/strict/clean#groupher-annotation=image')
  const image = page.locator(OVERLAY).getByAltText('历史标注截图')
  await expect(image).toBeVisible()
  expect(await image.evaluate((element) => (element as HTMLImageElement).naturalWidth)).toBe(1)
  expect(imageRequests).toBe(1)
})
