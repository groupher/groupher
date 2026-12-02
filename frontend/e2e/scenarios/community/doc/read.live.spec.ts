import { expect, test } from '../../../fixtures/users'

test('a guest opens the home docs landing page and reads the FAQ section', async ({
  page,
  sites,
}) => {
  await page.goto(`${sites.community}/home/doc`)
  await expect(page.getByText('常见问题', { exact: true })).toBeVisible()
  await expect(page.locator('link[rel="canonical"]')).toHaveAttribute('href', /\/home\/doc$/)
})
