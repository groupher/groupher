import { expect, type Page } from '@playwright/test'

/** Opens the hydrated account menu without racing its SSR-only trigger markup. */
export const openAccountMenu = async (page: Page): Promise<void> => {
  const trigger = page.getByRole('button', { name: 'Open account menu' })
  const menuAction = page.getByRole('button', { name: 'Log out', exact: true })
  await expect(async () => {
    if (!(await menuAction.isVisible())) await trigger.click()
    await expect(menuAction).toBeVisible({ timeout: 2_000 })
  }).toPass({ timeout: 20_000 })
}

/** Prove the signed-in shell accepts input before editing SSR controls. */
export async function visitSignedIn(page: Page, url: string) {
  await page.goto(url)
  // 菜单成功打开才证明 hydration 完成；后台请求不应阻挡真实交互。
  await openAccountMenu(page)
  await page.getByRole('button', { name: 'Open account menu' }).click()
  await expect(page.getByRole('button', { name: 'Log out' })).toBeHidden()
}
