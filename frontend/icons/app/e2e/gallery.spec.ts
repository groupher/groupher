import { expect, test } from './gallery-test'

const iconCard = (name: string, category?: string) => `${name}${category ? ` ${category}` : ''}`

test('finds icons by alias, previews size and theme, and copies JSX', async ({
  page,
  context,
  baseURL,
}, info) => {
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: baseURL })
  await page.goto('/')
  await expect(page.getByRole('heading', { name: 'Site Icons' })).toBeVisible()
  await page.getByRole('searchbox', { name: '搜索' }).fill('dismiss')
  await page.getByRole('button', { name: iconCard('Close', 'actions'), exact: true }).click()
  const detail = page.getByRole('complementary', { name: 'Close 详情' })
  await expect(detail.locator('svg')).toHaveCount(2)
  await page.getByLabel('预览尺寸').selectOption('xl')
  await expect(detail.locator('svg').first()).toHaveCSS('width', '24px')
  await detail.getByRole('button', { name: '复制 JSX' }).click()
  await expect(detail.getByRole('status').filter({ hasText: '已复制' })).toHaveCount(1)
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toBe('import * as Icon from \'@groupher/icons/site\'\n\n<Icon.Close size="xl" />')
  await detail.getByRole('button', { name: '复制 CDN 地址' }).click()
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toBe('https://icons.groupher.com/site/close.svg')
  await detail.getByRole('button', { name: '复制 Lit' }).click()
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toContain('@groupher/icons/svg/site/Close.svg?raw')
  await page.getByRole('button', { name: '深色', exact: true }).click()
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
  await page.screenshot({ path: info.outputPath('site-dark.png'), fullPage: true })
  expect(errors).toEqual([])
})

test('opens a Logo, compares paired states and looks up a persisted Hub icon', async ({
  page,
  context,
  baseURL,
}, info) => {
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: baseURL })
  await page.setViewportSize({ width: 390, height: 844 })
  await page.goto('/#logos')
  await page.getByRole('searchbox', { name: '搜索' }).fill('github')
  await page.getByLabel('分类').selectOption('dev')
  await page.getByRole('button', { name: iconCard('GitHub', 'dev'), exact: true }).click()
  const detail = page.getByRole('complementary', { name: 'GitHub 详情' })
  await expect(detail.getByRole('button', { name: '复制 CDN 地址' })).toHaveCount(0)
  await detail.getByRole('button', { name: '复制 JSX' }).click()
  await expect(detail.getByRole('status').filter({ hasText: '已复制' })).toHaveCount(1)
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toBe("import * as Logo from '@groupher/icons/logos'\n\n<Logo.GitHub />")

  await page.getByRole('link', { name: 'Compare' }).click()
  await page.getByRole('combobox', { name: '语义', exact: true }).selectOption('Bookmark')
  await expect(page.getByRole('heading', { name: 'phosphor' })).toBeVisible()
  await expect(page.getByText(/bookmark-simple:fill/)).toBeVisible()
  await expect(
    page
      .getByRole('article')
      .filter({ has: page.getByRole('heading', { name: 'phosphor' }) })
      .getByText('Bookmarked', { exact: true }),
  ).toBeVisible()
  await page.screenshot({ path: info.outputPath('compare-mobile.png'), fullPage: true })

  await page.getByRole('link', { name: 'IconHub' }).click()
  await page.getByRole('combobox', { name: 'Provider', exact: true }).selectOption('phosphor')
  await page.getByRole('searchbox', { name: '搜索自选图标' }).fill('file-text')
  await page.getByRole('button', { name: 'file-text', exact: true }).click()
  await expect(
    page.getByRole('complementary').getByText('/icons/phosphor/file-text.svg', { exact: true }),
  ).toBeVisible()
  await expect(
    page.getByRole('complementary').getByText(/<IconHub provider="phosphor" icon="file-text"/),
  ).toBeVisible()
})

test('loads Devicon previews from the Gallery artifact', async ({ page }) => {
  await page.goto('/#hub')
  await page.getByRole('combobox', { name: 'Provider', exact: true }).selectOption('dev')
  await page.getByRole('searchbox', { name: '搜索自选图标' }).fill('github')
  const icon = page.getByRole('button', { name: 'github', exact: true }).locator('img')
  await expect(icon).toHaveAttribute('src', '/gallery-assets/hub/devicon/github-original.svg')
  await expect
    .poll(() => icon.evaluate((image) => (image as HTMLImageElement).naturalWidth))
    .toBeGreaterThan(0)
})

test('keeps audit out of the public Gallery', async ({ page }) => {
  await page.goto('/#audit')
  await expect(page.getByRole('heading', { name: 'Site Icons' })).toBeVisible()
  await expect(page.getByRole('link', { name: 'Audit', exact: true })).toHaveCount(0)
  const status = await page.evaluate(async () => (await fetch('/gallery-audit')).status)
  expect(status).toBe(404)
})

test('renders platform logos inline and the other fixed logos from the sprite', async ({
  page,
}) => {
  const spriteRequests = new Set<string>()
  page.on('request', (request) => {
    const pathname = new URL(request.url()).pathname
    if (pathname.endsWith('.sprite.svg')) spriteRequests.add(pathname)
  })
  await page.goto('/#logos')
  const search = page.getByRole('searchbox', { name: '搜索' })
  for (const name of ['GitHub', 'LinuxDo', 'Firefox']) {
    await search.fill(name)
    const mark = page.getByRole('button', { name: new RegExp(`^${name} `) }).locator('svg')
    await expect(mark.locator('path').first()).toBeAttached()
    await expect(mark.locator('use')).toHaveCount(0)
  }
  await search.fill('WeChat')
  const mark = page.getByRole('button', { name: /^WeChat / }).locator('svg')
  const use = mark.locator('use')
  await expect(use).toHaveAttribute('href', '/icons/logos.sprite.svg#WeChat')
  await expect
    .poll(() => use.evaluate((node) => (node as SVGUseElement).getBBox().width))
    .toBeGreaterThan(0)
  await expect(mark.locator('path, defs')).toHaveCount(0)
  expect([...spriteRequests]).toEqual(['/icons/logos.sprite.svg'])
})
