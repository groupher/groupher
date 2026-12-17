import { expect, test, type Page } from '@playwright/test'

const OVERLAY = 'groupher-widget-overlay'

type Draft = {
  key: string
  target: { kind: 'post' | 'comment'; key: string }
  body: string
  annotations: Array<{
    id: string
    kind: 'point' | 'region'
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
  expect(annotations.map((item) => item.kind).sort()).toEqual(['point', 'region', 'region'])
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
  await expect.poll(async () => (await handle.boundingBox())?.x).toBeCloseTo(grip.x + 30, 0)
  await expect.poll(async () => (await handle.boundingBox())?.y).toBeCloseTo(grip.y + 20, 0)
  const after = await box.getAttribute('style')
  expect(after).toBe(before)

  const width = await box.evaluate((element) => element.getBoundingClientRect().width)
  expect(Math.round(width)).toBe(28)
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

  await page.evaluate(() => (window as any).__fixture.missingIdentity(false))
  await expect(
    page.locator(`${OVERLAY} .row`).filter({ hasText: '元素：订单 1001' }),
  ).toContainText('元素')
  await expect(page.locator(`${OVERLAY} .box`)).toHaveCount(4)
  await page.screenshot({ path: '.playwright/e2e-identity.png' })
})

test('draft survives SPA navigation and reload without business writes', async ({ page }) => {
  await openPanel(page, '/strict/clean')
  const before = await writes(page)
  await page.locator('[data-body]').fill('第一阶段草稿')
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
  await createPoint(page, 'no-cors-image', '截图矩阵')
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
  await openPanel(failed)
  await expect(failed.locator('groupher-widget .storage-note')).toBeVisible()
  await failed.locator('groupher-widget [data-body]').fill('内存草稿')
  await failed.locator('groupher-widget .preview').click()
  await expect(failed.locator('groupher-widget [data-preview]')).toBeVisible()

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

test('settings surface identity and clear removes the local draft', async ({ page }) => {
  await openPanel(page, '/strict/cart')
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
  await expect(page.locator('groupher-widget .draft-item')).toHaveCount(0)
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
  await overlay.locator('[data-action="visibility"]').click()
  await page.keyboard.press('Escape')
  await expect(badge).toHaveCount(0)
  await backToWidget(page)
  await page.getByRole('button', { name: '查看截图：核对编号' }).click()
  await expect(page.locator('.screenshot-preview')).toContainText('核对编号')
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
    const swatch = document.createElement('div')
    swatch.id = 'capture-colour'
    Object.assign(swatch.style, {
      position: 'absolute',
      left: '200px',
      top: '180px',
      width: '60px',
      height: '60px',
      backgroundColor: 'rgb(211, 61, 73)',
      zIndex: '10',
    })
    el.parentElement!.append(swatch)
    const rect = swatch.getBoundingClientRect()
    return { x: rect.left + 30, y: rect.top + 30 }
  })
  await page.mouse.click(point.x, point.y)
  await expect(page.locator(`${OVERLAY} textarea`)).toBeVisible()
  await page.evaluate(() => {
    document.getElementById('capture-colour')!.style.backgroundColor = 'blue'
    window.scrollBy(0, 120)
  })
  await saveNote(page, '选取瞬间')
  await waitForShot(page, '选取瞬间', 'ok')
  const shot = (await draftByNote(page, '选取瞬间'))!.screenshot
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
