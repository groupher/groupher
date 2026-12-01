import { visitSignedIn } from '../../fixtures/account-menu'
import { expect, test } from '../../fixtures/users'

test('owner saves the Open Graph site name and a guest receives it in Community HTML', async ({
  users,
  sites,
  page: guest,
}) => {
  const owner = await users.open('owner')
  await visitSignedIn(owner, `${sites.dash}/${users.community}/seo`)
  const name = `Community ${users.community}`
  const input = owner.getByLabel('og:site_name', { exact: true })
  await input.fill(name)
  const save = owner.getByRole('button', { name: /^(Save|确定)$/ })
  await save.click()
  await expect(save).toHaveCount(0)
  await owner.reload()
  await expect(input).toHaveValue(name)
  await guest.goto(`${sites.community}/${users.community}/about`)
  await expect(guest.locator('meta[property="og:site_name"]')).toHaveAttribute('content', name)
})
