import { expect, type Page, test } from '@playwright/test'

async function openDashboard(page: Page, reload = false) {
  await page.goto('/')
  if (reload) await page.reload()

  const frame = page.locator('#dashboard-appearance .dashboard-intro-frame')
  const themeButton = frame.getByRole('button', { name: 'Change demo theme color' })
  // The router can restore the scroll position while the SSR page is hydrating.
  // Start interactions once the first visible demo has mounted at its final position.
  await expect
    .poll(
      async () => {
        await frame.scrollIntoViewIfNeeded()
        return themeButton.isVisible()
      },
      { timeout: 15_000 },
    )
    .toBe(true)
}

test('reading and keyboard navigation select the same dashboard section and backdrop', async ({
  page,
}) => {
  await page.setViewportSize({ width: 1280, height: 800 })
  await openDashboard(page)
  const dashboard = page.locator('[data-landing-section="dashboard"]')
  const nav = dashboard.getByRole('navigation')
  const active = nav.locator('[aria-current="location"]')
  const checklist = dashboard.locator('#dashboard-post li').last()

  await checklist.evaluate((item) => item.scrollIntoView({ block: 'center' }))
  await expect(active).toHaveAttribute('href', '#dashboard-post')
  await expect(dashboard.locator('.dashboard-intro-backdrop .landing-gradient-blue')).toHaveCSS(
    'opacity',
    '1',
  )

  await nav.getByRole('link', { name: 'Admins & permissions' }).focus()
  await page.keyboard.press('Enter')
  await expect(dashboard.locator('#dashboard-admins')).toBeFocused()
  await expect(active).toHaveAttribute('href', '#dashboard-admins')

  await checklist.evaluate((item) => item.scrollIntoView({ block: 'center' }))
  await expect(active).toHaveAttribute('href', '#dashboard-post')
})

test('mobile readers see the chapter heading, demo and checklist in one column', async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await page.emulateMedia({ reducedMotion: 'reduce' })
  await openDashboard(page)
  const chapter = page.locator('#dashboard-appearance')
  await chapter.scrollIntoViewIfNeeded()
  await expect(page.locator('.dashboard-intro-nav')).toBeHidden()
  await expect(chapter.getByRole('heading', { name: 'Layout & style' })).toBeVisible()
  const demo = chapter.getByRole('button', { name: 'Change demo theme color' })
  await expect(demo).toBeVisible()
  await expect(chapter.getByRole('listitem').last()).toContainText('frosted glass')
  const canvas = await chapter.locator('.dashboard-intro-canvas').boundingBox()
  expect(canvas).not.toBeNull()
  expect(canvas!.x).toBeGreaterThanOrEqual(0)
  expect(canvas!.x + canvas!.width).toBeLessThanOrEqual(391)
})

test('the English feature grid and dashboard demos keep their language after reload', async ({
  page,
}) => {
  await openDashboard(page, true)
  await expect(page.locator('html')).toHaveAttribute('lang', 'en')
  const grid = page.getByRole('heading', { name: 'Flexible deployment' }).locator('../..')
  await expect(grid.getByRole('heading')).toHaveCount(6)
  await expect(grid).not.toContainText(/\p{Script=Han}/u)

  const chapters = page.locator('[data-landing-section="dashboard"] section')
  await expect(chapters).toHaveCount(7)
  for (const chapter of await chapters.all()) {
    const canvas = chapter.locator('.dashboard-intro-canvas')
    await canvas.scrollIntoViewIfNeeded()
    await expect(canvas.locator(':scope > *').first()).toBeVisible()
    await expect(chapter).not.toContainText(/\p{Script=Han}/u)
    await expect(chapter.getByText('--', { exact: true })).toHaveCount(0)
  }
})

test('resizing across a chapter boundary updates the highlighted chapter', async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 700 })
  await openDashboard(page)
  const next = page.locator('#dashboard-post')
  const current = page.locator('.dashboard-intro-nav [aria-current="location"]')
  await next.evaluate((section) => window.scrollBy(0, section.getBoundingClientRect().top - 400))
  await expect(current).toHaveAttribute('href', '#dashboard-appearance')
  await page.setViewportSize({ width: 1280, height: 900 })
  await expect(current).toHaveAttribute('href', '#dashboard-post')
})
