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
  await expect(detail.getByRole('status')).toContainText('已复制')
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(
    'import Close from \'@groupher/icons/site/Close\'\n\n<Close size="xl" />',
  )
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
  await detail.getByRole('button', { name: '复制 JSX' }).click()
  await expect(detail.getByRole('status')).toContainText('已复制')
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(
    "import GitHub from '@groupher/icons/logos/GitHub'\n\n<GitHub />",
  )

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

test('shows audit evidence or explicitly marks missing and stale reports', async ({ page }) => {
  await page.goto('/#audit')
  await expect(page.getByRole('heading', { name: '宿主实测' })).toBeVisible()
  const current = page.getByLabel('过滤审计结果')
  const unavailable = page.getByText(/引用报告已过期|当前环境没有可用的内部引用报告/)
  await expect(current.or(unavailable)).toBeVisible({ timeout: 25000 })
  if (await current.isVisible()) {
    await page.getByLabel('范围').selectOption('unresolved')
    await expect(page.getByRole('columnheader', { name: '记录' })).toBeVisible()
  }
})
