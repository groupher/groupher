import { expect, type Page, test } from '@playwright/test'

import { observe } from './observation'

/** Opens the hydrated account menu without racing its SSR-only trigger markup. */
export const openAccountMenu = async (page: Page): Promise<void> => {
  const trigger = page.getByRole('button', { name: 'Open account menu' })
  const menuAction = page.getByRole('button', { name: 'Log out', exact: true })
  await expect(async () => {
    if (!(await menuAction.isVisible())) await trigger.click()
    await expect(menuAction).toBeVisible({ timeout: 2_000 })
  }).toPass({ timeout: 20_000 })
}

const observedPages = new WeakSet<Page>()

/** 只观测现有应用标记。无标记时以关闭菜单前已确认可交互的时间为上界。 */
async function observeHydration(page: Page) {
  if (observedPages.has(page)) return
  await page.addInitScript(() => {
    const hydration = new MutationObserver(() => {
      if (document.documentElement?.dataset.hydrated !== 'true') return
      performance.mark('scenario-account-hydrated')
      hydration.disconnect()
    })
    hydration.observe(document, {
      attributes: true,
      attributeFilter: ['data-hydrated'],
      subtree: true,
    })
  })
  observedPages.add(page)
}

/** Prove the signed-in shell accepts input before editing SSR controls. */
export async function visitSignedIn(page: Page, url: string) {
  await observeHydration(page)
  await observe('browser.account-menu.navigation', () => page.goto(url))
  // 菜单成功打开才证明 hydration 完成；后台请求不应阻挡真实交互。
  await observe('browser.account-menu.open', () => openAccountMenu(page))
  const timing = await page.evaluate(() => {
    const navigation = performance.getEntriesByType('navigation')[0] as
      | PerformanceNavigationTiming
      | undefined
    const hydration = performance.getEntriesByName('scenario-account-hydrated', 'mark')[0]
    return {
      firstByteMs: navigation?.responseStart || null,
      loadMs: navigation?.loadEventEnd || null,
      hydrationMs: hydration?.startTime ?? null,
      menuReadyBeforeCloseUpperBoundMs: hydration ? null : performance.now(),
    }
  })
  await test.info().attach('scenario.observation', {
    contentType: 'application/json',
    body: JSON.stringify({ stage: 'browser.account-menu.timing', ...timing }),
  })
  await observe('browser.account-menu.close', async () => {
    await page.getByRole('button', { name: 'Open account menu' }).click()
    await expect(page.getByRole('button', { name: 'Log out' })).toBeHidden()
  })
}
