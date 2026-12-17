import { randomUUID } from 'node:crypto'
import { readFile, rm } from 'node:fs/promises'

import { expect, test } from '@playwright/test'

test('a Lord issues, uses and revokes a community API token', async ({
  page,
  baseURL,
  request,
  context,
}) => {
  const sessionPath = '.playwright/api-token-session'
  const session = await readFile(sessionPath, 'utf8')
  await rm(sessionPath)
  const name = `Report integration ${randomUUID()}`
  await context.addCookies([{ name: 'groupher-auth.token', value: session, url: baseURL! }])
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: baseURL! })
  await page.goto('/home/third-part/api-tokens?lang=en')
  await page.locator('input[name=name]').fill(name)
  await page.locator('input[name=expiry]').fill('2099-01-01T12:00')
  await page.getByRole('checkbox', { name: 'analysis.web.read' }).check()
  await expect(page.getByRole('checkbox', { name: 'ticket.read_internal' })).toHaveCount(0)
  await page.getByRole('button', { name: 'Create token', exact: true }).click()
  await page.getByRole('button', { name: 'Copy', exact: true }).click()
  const token = await page.evaluate(() => navigator.clipboard.readText())
  expect(token.startsWith('grp_')).toBe(true)
  await page.reload()
  const row = page.getByRole('article').filter({ hasText: name })
  await expect(row).toBeVisible()
  await expect(page.locator('input[readonly]')).toHaveCount(0)

  const call = (query: string, community = 'home') =>
    request.post('http://127.0.0.1:4001/api/graphql', {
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
})
