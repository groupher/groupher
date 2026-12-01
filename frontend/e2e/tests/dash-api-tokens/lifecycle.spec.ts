import { readFile } from 'node:fs/promises'

import { expect, test } from '@playwright/test'

test('a Lord issues, uses and revokes a community API token', async ({
  page,
  baseURL,
  request,
  context,
}) => {
  const session = await readFile('.playwright/api-token-session', 'utf8')
  await context.addCookies([{ name: 'groupher-auth.token', value: session, url: baseURL! }])
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: baseURL! })
  await page.goto('/home/third-part/api-tokens?lang=en')
  await page.locator('input[name=name]').fill('Report integration')
  await page.locator('input[name=expiry]').fill('2099-01-01T12:00')
  await page.getByRole('checkbox', { name: 'analysis.web.read' }).check()
  await page.getByRole('button', { name: 'Create token', exact: true }).click()
  await page.getByRole('button', { name: 'Copy', exact: true }).click()
  const token = await page.evaluate(() => navigator.clipboard.readText())
  expect(token.startsWith('grp_')).toBe(true)
  await page.reload()
  await expect(page.getByText('Report integration')).toBeVisible()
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
  await page.getByRole('button', { name: 'Revoke', exact: true }).click()
  await expect(page.getByText('Revoked', { exact: true })).toBeVisible()
  expect((await call(analytics)).status()).toBe(401)
})
