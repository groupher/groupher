import { expect, test } from '../../fixtures/users'
import { visit, visitSignedIn } from '../browser-phase'

// 仅导航和拒绝读取共享身份；每项仍使用独立浏览器上下文。
test.use({ sharedSeedRoles: ['editor'] })

test(
  'four Workspace tabs preserve their last page and the CMS channel return source',
  { annotation: { type: 'e2e-key', description: 'workspace.cms.settings-return' } },
  async ({ users, sites }) => {
    const page = await users.open('owner')
    const community = `${sites.workspace}/${users.community}`
    const cmsUrl = `${community}/cms?lang=en`
    await visitSignedIn(page, cmsUrl)
    const tabs = page.getByRole('navigation', { name: 'Workspace', exact: true })
    const tab = (name: string) => tabs.getByRole('link', { name, exact: true })
    await expect(page.locator('main.container-workspace-wrapper')).toHaveCSS('max-width', '1400px')
    await expect(tabs.getByRole('link')).toHaveCount(4)
    await page.getByRole('link', { name: 'Posts', exact: true }).first().click()
    await page.getByRole('link', { name: 'Channel settings', exact: true }).waitFor()
    await expect(page).toHaveURL(/\/post\/content(?:\?|$)/)
    const postUrl = page.url()
    await page.getByRole('link', { name: 'Channel settings', exact: true }).click()
    await expect(tab('Dash')).toHaveAttribute('aria-current', 'page')
    await expect(page).toHaveURL(/\/post\/layout(?:\?|$)/)
    await page.getByRole('link', { name: 'SEO', exact: true }).click()
    await expect(tab('Dash')).toHaveAttribute('href', /\/seo(?:\?|$)/)
    const seoUrl = page.url()
    await tab('CMS').click()
    await expect(page.getByRole('link', { name: 'Channel settings', exact: true })).toBeVisible()
    await expect(page).toHaveURL(postUrl)
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(tab('CMS')).toHaveAttribute('href', /\/cms(?:\?|$)/)
    await expect(page).toHaveURL(cmsUrl)

    await tab('Dash').click()
    await expect(tab('Dash')).toHaveAttribute('aria-current', 'page')
    await expect(page).toHaveURL(seoUrl)
    await tab('Insights').click()
    await expect(tab('Insights')).toHaveAttribute('aria-current', 'page')
    await page.getByRole('link', { name: 'Trends', exact: true }).click()
    await expect(tab('Insights')).toHaveAttribute('href', /\/trend(?:\?|$)/)
    const trendUrl = page.url()
    await tab('Home').click()
    await expect(tab('Home')).toHaveAttribute('aria-current', 'page')
    await page.getByRole('link', { name: 'Favorites', exact: true }).click()
    await expect(page.getByText('No favorites yet')).toBeVisible()
    const favoritesUrl = page.url()

    await tab('CMS').click()
    await expect(tab('CMS')).toHaveAttribute('aria-current', 'page')
    await expect(page).toHaveURL(cmsUrl)
    await page.getByRole('link', { name: 'Import & Export', exact: true }).first().click()
    await expect(page.getByRole('heading', { name: 'Export docs', exact: true })).toBeVisible()
    await expect(page.getByRole('link', { name: 'Bulk Import', exact: true })).toHaveAttribute(
      'href',
      /\/doc\/import/,
    )
    await tab('Insights').click()
    await expect(tab('Insights')).toHaveAttribute('aria-current', 'page')
    await expect(page).toHaveURL(trendUrl)
    await tab('Home').click()
    await expect(page.getByText('No favorites yet')).toBeVisible()
    await expect(page).toHaveURL(favoritesUrl)
    await page.goBack()
    await expect(tab('Insights')).toHaveAttribute('aria-current', 'page')
    await expect(page).toHaveURL(trendUrl)
    await page.goForward()
    await expect(page).toHaveURL(favoritesUrl)
  },
)

test.describe('workspace permission roles', () => {
  test.use({ seedRoles: ['editor'] })

  test(
    'a configuration-only member sees Dash and cannot enter CMS',
    { annotation: { type: 'e2e-key', description: 'workspace.navigation.permissions' } },
    async ({ users, sites }) => {
      const page = await users.open('editor')
      const community = `${sites.workspace}/${users.community}`
      await visitSignedIn(page, `${community}?lang=en`)
      const tabs = page.getByRole('navigation', { name: 'Workspace', exact: true })
      await expect(page).toHaveURL(/\/settings(?:\?|$)/)
      await expect(tabs.getByRole('link')).toHaveCount(1)
      await expect(tabs.getByRole('link', { name: 'Dash' })).toHaveAttribute('aria-current', 'page')
      await expect(
        page.getByRole('link', { name: 'Appearance', exact: true }).first(),
      ).toBeVisible()
      await visit(page, `${community}/communities?lang=en`)
      const communityLink = page.locator(`a[href="/${users.community}?lang=en"]`)
      await expect(communityLink).toBeVisible()
      await communityLink.click()
      await expect(page).toHaveURL(/\/settings(?:\?|$)/)
      await visit(page, `${community}/post/content?lang=en`)
      await expect(
        page.getByRole('heading', { name: 'You do not have access to this Workspace section' }),
      ).toBeVisible()
    },
  )

  test(
    'History Activity reads real community events under the audit permission',
    { annotation: { type: 'e2e-key', description: 'workspace.activity.read' } },
    async ({ users, sites }) => {
      const owner = await users.open('owner')
      const community = `${sites.workspace}/${users.community}`
      await visitSignedIn(owner, `${community}/activity?lang=en`)
      const tabs = owner.getByRole('navigation', { name: 'Workspace', exact: true })
      await expect(tabs.getByRole('link', { name: 'Insights' })).toHaveAttribute(
        'aria-current',
        'page',
      )
      await expect(owner.getByRole('heading', { name: 'Activity' })).toBeVisible()
      await expect(owner.getByText('Loading activity…')).toBeHidden()
      await expect(owner.getByText('Unable to load activity.')).toHaveCount(0)
      await expect(
        owner.locator('article').first().or(owner.getByText('No activity matches these filters.')),
      ).toBeVisible()
      const editor = await users.open('editor')
      await editor.goto(`${community}/activity?lang=en`)
      await expect(
        editor.getByRole('heading', { name: 'You do not have access to this Workspace section' }),
      ).toBeVisible()
    },
  )
})
