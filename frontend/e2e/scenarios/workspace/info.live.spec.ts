import { UpdateDashboardBaseInfoDocument } from '../../../core/lib/graphql/generated/graphql'
import { visitSignedIn } from '../../fixtures/account-menu'
import { updateDashboard } from '../../fixtures/dashboard'
import { expect, test } from '../../fixtures/users'

test.use({ seedRoles: ['editor'] })

test(
  'owner updates the description through Workspace API and another admin reads it in the form',
  { annotation: { type: 'e2e-key', description: 'workspace.info.update' } },
  async ({ users, sites }) => {
    await users.grantGlobal('editor', 'community.update')
    const owner = await users.open('owner')
    const editor = await users.open('editor')
    const info = `${sites.workspace}/${users.community}/info`
    const description = `Description for ${users.community}`
    await visitSignedIn(owner, info)
    await updateDashboard(owner, UpdateDashboardBaseInfoDocument, {
      community: users.community,
      desc: description,
    })
    await visitSignedIn(editor, info)
    await expect(editor.getByPlaceholder(/一句话简介|One-line intro/)).toHaveValue(description)
  },
)
