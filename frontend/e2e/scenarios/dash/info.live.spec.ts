import { visitSignedIn } from '../../fixtures/account-menu'
import { expect, test } from '../../fixtures/users'

test('owner updates the community description and another admin sees it on a fresh visit', async ({
  users,
  sites,
}) => {
  const owner = await users.open('owner')
  const editor = await users.open('editor')
  const info = `${sites.dash}/${users.community}/info`
  const description = `Description for ${users.community}`
  await visitSignedIn(owner, info)
  await owner.getByPlaceholder(/一句话简介|One-line intro/).fill(description)
  const save = owner.getByRole('button', { name: /^(Save|确定)$/ })
  await save.click()
  await expect(save).toHaveCount(0)
  await visitSignedIn(editor, info)
  await expect(editor.getByPlaceholder(/一句话简介|One-line intro/)).toHaveValue(description)
})
