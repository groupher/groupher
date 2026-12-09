import { expect, test } from '@playwright/test'

test('scroll and keyboard navigation select gallery chapters', async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 800 })
  await page.goto('/')
  const nav = page.locator('.dashboard-intro-nav')
  const active = nav.locator('[aria-current="location"]')
  await expect
    .poll(async () => {
      await page
        .locator('#dashboard-cms figure')
        .first()
        .evaluate((el) => el.scrollIntoView({ block: 'center' }))
      return active.getAttribute('href')
    })
    .toBe('#dashboard-cms')
  await nav.locator('[href="#dashboard-admins"]').focus()
  await page.keyboard.press('Enter')
  await expect(page.locator('#dashboard-admins')).toBeFocused()
  await expect(active).toHaveAttribute('href', '#dashboard-admins')
  await expect(nav.locator('a').last()).toHaveAttribute('href', '#dashboard-classic')
})

test('mobile gallery and classic demos remain accessible', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await page.goto('/')
  const gallery = page.locator('#dashboard-appearance .dashboard-masonry')
  await expect(gallery).toHaveCSS('column-count', '1')
  await expect(gallery.locator('figure')).toHaveCount(4)
  const demo = page.locator('#classic-appearance .dashboard-intro-frame')
  await demo.scrollIntoViewIfNeeded()
  await demo.getByRole('button', { name: 'Change demo theme color' }).click()
  await expect(page.locator('#dashboard-classic .dashboard-intro-frame')).toHaveCount(7)
})
