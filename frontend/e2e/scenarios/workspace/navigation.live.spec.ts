import { visitSignedIn } from '../../fixtures/account-menu'
import { expect, test } from '../../fixtures/users'

test(
  'CMS channel navigation preserves the working page and its original parent after Settings',
  { annotation: { type: 'e2e-key', description: 'workspace.cms.settings-return' } },
  async ({ users, sites }) => {
    const page = await users.open('owner')
    const cmsUrl = `${sites.workspace}/${users.community}/cms?lang=en`
    await visitSignedIn(page, cmsUrl)
    await expect(page.locator('main.container-workspace-wrapper')).toHaveCSS('max-width', '1400px')
    await page.getByRole('link', { name: 'Posts', exact: true }).first().click()
    await expect(page).toHaveURL(/\/post\/content(?:\?|$)/)
    const postUrl = page.url()
    await page.getByRole('link', { name: 'Channel settings', exact: true }).click()
    await expect(page).toHaveURL(/\/post\/layout(?:\?|$)/)
    await page.getByRole('link', { name: 'SEO', exact: true }).click()
    await expect(page).toHaveURL(/\/seo(?:\?|$)/)
    await page.getByRole('link', { name: 'Back to Workspace', exact: true }).click()
    await expect(page).toHaveURL(postUrl)
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(page).toHaveURL(cmsUrl)
    await page.goBack()
    await expect(page).toHaveURL(postUrl)
    await page.goForward()
    await expect(page).toHaveURL(cmsUrl)
  },
)
