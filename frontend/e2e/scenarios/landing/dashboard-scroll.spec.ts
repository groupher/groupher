import { expect, test } from '@playwright/test'

test('scroll and keyboard navigation select gallery chapters', async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 800 })
  await page.goto('/')
  const nav = page.locator('.dashboard-intro-nav')
  const active = nav.locator('[aria-current="location"]')
  await expect
    .poll(
      async () => {
        await page
          .locator('#dashboard-cms figure')
          .first()
          .evaluate((el) => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
        return active.getAttribute('href')
      },
      { timeout: 15000 },
    )
    .toBe('#dashboard-cms')
  await nav.locator('[href="#dashboard-admins"]').focus()
  await page.keyboard.press('Enter')
  await expect(page.locator('#dashboard-admins')).toBeFocused()
  await expect(active).toHaveAttribute('href', '#dashboard-admins')
  await expect(nav.locator('a').last()).toHaveAttribute('href', '#dashboard-workspace')
})

test('mobile gallery renders standalone widgets in their assigned slots', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await page.goto('/')
  const gallery = page.locator('#dashboard-appearance .dashboard-masonry')
  await expect(gallery).toHaveCSS('column-count', '1')
  await expect(gallery.locator('figure')).toHaveCount(4)
  const demo = gallery.locator('.dashboard-layout-preview')
  await demo.scrollIntoViewIfNeeded()
  await demo.getByRole('button', { name: 'Change demo theme color' }).click()
  for (const [chapter, slots] of Object.entries({
    appearance: [3],
    cms: [2, 3],
    admins: [2],
    imports: [2],
    seo: [3],
  })) {
    const cards = page.locator(`#dashboard-${chapter} figure`)
    await expect(cards).toHaveCount(4)
    for (const slot of slots) {
      const widget = cards.nth(slot - 1)
      await expect(widget).toHaveClass('dashboard-widget')
      await expect(widget).toHaveAccessibleName(/.+/)
      await expect(widget.locator('figcaption')).toHaveCount(0)
      await expect(widget.locator(':scope > div')).toBeVisible()
    }
  }
  await expect(gallery.locator('figure').first().locator('figcaption')).toBeVisible()
  await expect(page.locator('.dashboard-widget')).toHaveCount(6)
  await expect(page.locator('#dashboard-classic')).toHaveCount(0)
})
