import { expect, test } from '@playwright/test'

test('Lord selects token grants and sees the secret only on issuance', async ({
  page,
  baseURL,
}) => {
  const name = 'Report integration'
  const action = 'analysis.web.read'
  const secret = 'fixture-only-plaintext'
  const entries: Array<{
    id: string
    name: string
    permissions: Record<string, boolean>
    prefix: string
    userId: string
    expiresAt: string
    revokedAt: string | null
  }> = []
  await page
    .context()
    .addCookies([{ name: 'groupher-auth.token', value: 'dash-smoke-token', url: baseURL! }])
  await page.route('**/graphql', async (route) => {
    const body = route.request().postDataJSON()
    let data
    if (body.query.includes('query ApiTokenGrantOptions')) {
      data = { apiTokenGrantOptions: [action, 'ticket.read_internal'] }
    } else if (body.query.includes('query PagedApiTokens')) {
      data = { pagedApiTokens: { entries, totalCount: entries.length } }
    } else if (body.query.includes('mutation CreateApiToken')) {
      expect(body.variables.community).toBe('home')
      const permissions = JSON.parse(body.variables.permissions)
      expect(permissions).toEqual({ [action]: true })
      entries.push({
        id: '1',
        name: body.variables.name,
        userId: '2',
        prefix: 'fixture',
        permissions,
        expiresAt: body.variables.expiresAt,
        revokedAt: null,
      })
      data = { createApiToken: { token: secret } }
    } else if (body.query.includes('mutation RevokeApiToken')) {
      expect(body.variables.id).toBe(entries[0].id)
      entries[0].revokedAt = new Date().toISOString()
      data = { revokeApiToken: entries[0] }
    } else {
      await route.continue()
      return
    }
    await route.fulfill({ json: { data } })
  })
  await page.goto('/home/third-part/api-tokens')
  await page.locator('input[name=name]').fill(name)
  await page.locator('input[name=expiry]').fill('2099-01-01T12:00')
  await page.getByRole('checkbox', { name: action }).check()
  await page.locator('button[type=submit]').click()
  await expect(page.locator('input[readonly]')).toHaveValue(secret)
  await page.reload()
  await expect(page.getByText(name)).toBeVisible()
  await expect(page.locator('input[readonly]')).toHaveCount(0)
  await page.getByRole('button', { name: /^(Revoke|撤销)$/ }).click()
  await expect(page.getByText(/^(Revoked|已撤销)$/)).toBeVisible()
})
