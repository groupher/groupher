import { expect, test } from '../../../fixtures/users'

test('a guest sees the public Kanban board', async ({ page, sites }) => {
  await page.goto(`${sites.community}/home/kanban`)
  await expect(
    page.getByRole('heading', { name: /^(Ticket board|工单看板)(?:\s+\d+)?$/ }),
  ).toBeVisible()
  await expect(page.getByRole('button', { name: /^\d+ (participants?|人参与)$/ })).toBeVisible()
})
