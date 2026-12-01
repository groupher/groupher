import { visitSignedIn } from '../../fixtures/account-menu'
import { expect, test } from '../../fixtures/users'

test('a guest reads the Kanban column name saved by the owner in Dash', async ({
  users,
  sites,
  page: guest,
}) => {
  const owner = await users.open('owner')
  const name = `Board ${users.community.slice(-6)}`
  await visitSignedIn(owner, `${sites.dash}/${users.community}/alias/kanban`)
  await owner
    .getByRole('button', { name: /^(修改|Edit)$/ })
    .first()
    .click()
  await owner.locator('input:focus').fill(name)
  await owner.getByRole('button', { name: /^(确定|Save)$/ }).click()
  await expect(owner.getByText(name, { exact: true })).toBeVisible()
  await guest.goto(`${sites.community}/${users.community}/kanban`)
  await expect(guest.getByText(name, { exact: true })).toBeVisible()
})
