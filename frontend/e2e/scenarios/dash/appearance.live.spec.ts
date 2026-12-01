import { expect, test } from '../../fixtures/users'

test('a theme editor publishes Solarized and a visitor reads the saved palette', async ({
  users,
  sites,
  page: visitor,
}) => {
  const editor = await users.open('editor')
  await visitor.goto(`${sites.community}/${users.community}/about`)
  const color = () =>
    visitor
      .locator('html')
      .evaluate((el) => getComputedStyle(el).getPropertyValue('--color-primary-custom').trim())
  const original = await color()
  expect(original).not.toBe('')
  const themeUrl = `${sites.dash}/${users.community}/appearance/theme`
  await editor.goto(themeUrl)
  const solarized = editor.getByRole('button', { name: 'Solarized', exact: true })
  await expect(solarized).toHaveAttribute('aria-pressed', 'false')
  await solarized.click()
  await editor.getByRole('button', { name: /^(Save|确定)$/ }).click()
  await expect(editor.getByText(/^(Settings saved|设置已保存)$/)).toBeVisible()
  await editor.reload()
  await expect(solarized).toHaveAttribute('aria-pressed', 'true')
  const confirmed = await editor
    .locator('html')
    .evaluate((el) => getComputedStyle(el).getPropertyValue('--color-primary-custom').trim())
  expect(confirmed).not.toBe(original)
  expect(confirmed).not.toBe('')
  await visitor.reload()
  await expect.poll(color).toBe(confirmed)
})

test('a limited admin cannot persist the same theme change', async ({ users, sites }) => {
  const limited = await users.open('limited')
  const owner = await users.open('owner')
  const url = `${sites.dash}/${users.community}/appearance/theme`
  await owner.goto(url)
  const saved = owner.getByRole('button', { name: 'Solarized', exact: true })
  await expect(saved).toHaveAttribute('aria-pressed', 'false')
  await limited.goto(url)
  await limited.getByRole('button', { name: 'Solarized', exact: true }).click()
  const result = limited.waitForResponse(
    (response) =>
      response.url().endsWith('/api/graphql') &&
      !!response.request().postData()?.includes('SelectThemePreset'),
  )
  await limited.getByRole('button', { name: /^(Save|确定)$/ }).click()
  const payload = await (await result).json()
  expect(JSON.stringify(payload.errors)).toMatch(/permission_denied|passport|forbidden|4616/i)
  await owner.reload()
  await expect(saved).toHaveAttribute('aria-pressed', 'false')
})
