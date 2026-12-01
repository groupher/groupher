import { UpdateDashboardNameAliasDocument } from '../../../core/lib/graphql/generated/graphql'
import { visitSignedIn } from '../../fixtures/account-menu'
import { updateDashboard } from '../../fixtures/dashboard'
import { expect, test } from '../../fixtures/users'

test('a guest reads the Kanban column name saved by the owner through the Dash API', async ({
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
  await owner.getByRole('button', { name: /^(Cancel|取消)$/ }).click()
  await updateDashboard(owner, UpdateDashboardNameAliasDocument, {
    community: users.community,
    nameAlias: [{ slug: 'todo', original: 'Todo', group: 'kanban', name }],
  })
  await guest.goto(`${sites.community}/${users.community}/kanban`)
  await expect(guest.getByText(name, { exact: true })).toBeVisible()
})
