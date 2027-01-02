import { expect, test } from '../../fixtures/users'

test.use({ siteApps: ['community'] })

test(
  'a guest sees the community introduction and statistics',
  { annotation: { type: 'e2e-key', description: 'community.about.read' } },
  async ({ page, sites }) => {
    await page.goto(`${sites.community}/home/about`)
    await expect(page.getByText('社区简介', { exact: true })).toBeVisible()
    await expect(page.getByText('社区概况', { exact: true })).toBeVisible()
  },
)
