import { expect, test } from '@playwright/test'

test('landing home renders', async ({ page }) => {
  await page.goto('/')
  await expect(page).toHaveURL(/\/$/)
})

test('landing header opens the solution, community and docs panels', async ({ page }) => {
  await page.goto('/')
  const header = page.locator('header').first()

  const solution = header.locator('button').filter({ hasText: '解决方案' })
  const discussion = header.getByText('讨论区', { exact: true })
  // SSR renders the trigger before React can handle its first hover.
  await expect(async () => {
    await page.mouse.move(0, 0)
    await solution.hover()
    await expect(discussion).toBeVisible({ timeout: 1_000 })
  }).toPass({ timeout: 15_000 })

  await header.locator('button').filter({ hasText: /^社区/ }).hover()
  await expect(header.getByText('官方论坛', { exact: true })).toBeVisible()

  await header.locator('button').filter({ hasText: /^文档/ }).hover()
  await expect(header.getByText('管理后台', { exact: true })).toBeVisible()
})
