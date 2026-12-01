import { expect, test } from '../../../fixtures/users'

test('a guest can open a release from the Changelog list', async ({ page, sites }) => {
  await page.goto(`${sites.community}/home/changelog`)
  const release = page.getByRole('link', { name: /Cloudflare preview routing enabled/ })
  await release.click()
  await expect(page).toHaveURL(/\/home\/changelog\/\d+$/)
  await expect(page.getByTestId('article-body')).toContainText(/\S/)
  await page.reload()
  await expect(page).toHaveTitle(/Cloudflare preview routing enabled/)
})
