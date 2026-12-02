import { expect, test } from '../../../fixtures/users'

test('a guest sees the public Kanban board', async ({ page, sites }) => {
  await page.goto(`${sites.community}/home/kanban`)
  await expect(page.getByRole('heading', { name: /看板墙/ })).toBeVisible()
  await expect(page.getByText('参与者', { exact: true })).toBeVisible()
})
