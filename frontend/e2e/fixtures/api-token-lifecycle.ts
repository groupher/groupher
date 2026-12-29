import { randomUUID } from 'node:crypto'

import { expect, type APIRequestContext, type Page } from '@playwright/test'

/** 签发、调用和撤销当前测试账号的临时 API 凭据。 */
export async function exerciseApiToken(page: Page, request: APIRequestContext, endpoint: string) {
  const context = page.context()
  const name = `Report integration ${randomUUID()}`
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], {
    origin: new URL(page.url()).origin,
  })
  await page.locator('input[name=name]').fill(name)
  await page.locator('input[name=expiry]').fill('2099-01-01T12:00')
  await page.getByRole('checkbox', { name: 'Read website analytics' }).check()
  await expect(page.getByRole('checkbox', { name: 'Read internal tickets' })).toBeVisible()
  await page.getByRole('button', { name: 'Create token', exact: true }).click()
  await page.getByRole('button', { name: 'Copy', exact: true }).click()
  const token = await page.evaluate(() => navigator.clipboard.readText())
  expect(token.startsWith('grp_')).toBe(true)
  await page.reload()
  const row = page.getByRole('article').filter({ hasText: name })
  await expect(row).toBeVisible()
  await expect(page.locator('input[readonly]')).toHaveCount(0)

  const call = (query: string, community = 'home') =>
    request.post(endpoint, {
      headers: { authorization: `Bearer ${token}` },
      data: { query, variables: { community } },
    })
  const analytics =
    'query($community:String!){analysisTrendsOverview(community:$community){status}}'
  const allowed = await call(analytics)
  expect(allowed.status()).toBe(200)
  expect((await allowed.json()).data.analysisTrendsOverview.status).toBeTruthy()
  expect(await (await call(analytics, 'another-community')).json()).toHaveProperty('errors')
  expect(
    await (
      await call('query($community:String!){ticketPageInternal(community:$community){entries{id}}}')
    ).json(),
  ).toHaveProperty('errors')
  await row.getByRole('button', { name: `Revoke ${name}`, exact: true }).click()
  await expect(row.getByText('Revoked', { exact: true })).toBeVisible()
  expect((await call(analytics)).status()).toBe(401)
}
