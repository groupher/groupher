import { UpdateDashboardNameAliasDocument } from '../../../core/lib/graphql/generated/graphql'
import { visitSignedIn } from '../../fixtures/account-menu'
import { updateDashboard } from '../../fixtures/dashboard'
import { expect, test } from '../../fixtures/users'

test(
  'a guest reads the Kanban column name saved by the owner through the Workspace API',
  { annotation: { type: 'e2e-key', description: 'workspace.kanban.rename' } },
  async ({ users, sites, page: guest }) => {
    const owner = await users.open('owner')
    const name = `Board ${users.community.slice(-6)}`
    await visitSignedIn(owner, `${sites.workspace}/${users.community}/alias/kanban`)
    const original = '待办'
    const column = owner.getByTestId('alias-todo')
    await expect(column.getByText(original, { exact: true })).toBeVisible()
    await column.getByRole('button', { name: /^(修改|Edit)$/ }).click()
    await column.getByRole('textbox').fill(name)
    await column.getByRole('button', { name: /^(Cancel|取消)$/ }).click()
    await expect(column.getByText(name, { exact: true })).toHaveCount(0)
    await expect(column.getByRole('button', { name: /^(修改|Edit)$/ })).toBeVisible()
    await updateDashboard(owner, UpdateDashboardNameAliasDocument, {
      community: users.community,
      nameAlias: [{ slug: 'todo', original, group: 'kanban', name }],
    })
    await guest.goto(`${sites.community}/${users.community}/kanban`)
    await expect(guest.getByText(name, { exact: true })).toBeVisible()
  },
)
