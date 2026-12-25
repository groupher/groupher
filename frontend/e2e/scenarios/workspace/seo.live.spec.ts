import { UpdateDashboardSeoDocument } from '../../../core/lib/graphql/generated/graphql'
import { visitSignedIn } from '../../fixtures/account-menu'
import { updateDashboard } from '../../fixtures/dashboard'
import { expect, test } from '../../fixtures/users'

test(
  'owner edits SEO, saves via Workspace API and a guest receives the Open Graph metadata',
  { annotation: { type: 'e2e-key', description: 'workspace.seo.update' } },
  async ({ users, sites, page: guest }) => {
    const owner = await users.open('owner')
    await visitSignedIn(owner, `${sites.workspace}/${users.community}/seo`)
    const name = `Community ${users.community}`
    const input = owner.getByLabel('og:site_name', { exact: true })
    await input.fill(name)
    await expect(owner.getByRole('button', { name: /^(Save|确定)$/ })).toBeVisible()
    await owner.getByRole('button', { name: /^(Cancel|取消)$/ }).click()
    await expect(input).not.toHaveValue(name)
    await updateDashboard(owner, UpdateDashboardSeoDocument, {
      community: users.community,
      ogSiteName: name,
      seoEnable: true,
    })
    await owner.reload()
    await expect(input).toHaveValue(name)
    await guest.goto(`${sites.community}/${users.community}/about`)
    await expect(guest.locator('meta[property="og:site_name"]')).toHaveAttribute('content', name)
  },
)
