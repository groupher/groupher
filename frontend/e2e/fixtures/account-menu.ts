import { expect, type Page } from '@playwright/test'

/** Opens the hydrated account menu without racing its SSR-only trigger markup. */
export const openAccountMenu = async (page: Page): Promise<void> => {
  const trigger = page.getByRole('button', { name: 'Open account menu' })
  const menuAction = page.getByRole('button', { name: /^(Log out|Login & devices)$/ })
  await expect(trigger).toBeVisible()

  for (let attempt = 0; attempt < 3; attempt += 1) {
    await trigger.click()

    try {
      await expect(menuAction.first()).toBeVisible({ timeout: 2_000 })
      return
    } catch {
      // SSR can expose the trigger just before hydration attaches its click handler.
    }
  }

  throw new Error('Account menu did not become interactive after hydration.')
}

/** Prove the signed-in shell accepts input before editing SSR controls. */
export async function visitSignedIn(page: Page, url: string) {
  await page.goto(url)
  await openAccountMenu(page)
  await page.getByRole('button', { name: 'Open account menu' }).click()
  await expect(page.getByRole('button', { name: 'Log out' })).toBeHidden()
}
