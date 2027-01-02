import { visitSignedIn } from '../../fixtures/account-menu'
import { isolatedReads } from '../../fixtures/isolated-reads'
import { expect, test } from '../../fixtures/users'

test.describe('theme editor', () => {
  test.use({ seedRoles: ['editor'] })

  test(
    'a theme editor publishes Solarized and a visitor reads the saved palette',
    { annotation: { type: 'e2e-key', description: 'workspace.appearance.publish' } },
    async ({ users, sites, page: visitor }) => {
      const editor = await users.open('editor')
      const themeUrl = `${sites.workspace}/${users.community}/appearance/theme`
      await isolatedReads(
        visitor.goto(`${sites.community}/${users.community}/about`),
        visitSignedIn(editor, themeUrl),
      )
      const color = () =>
        visitor
          .locator('html')
          .evaluate((el) => getComputedStyle(el).getPropertyValue('--color-primary-custom').trim())
      const original = await color()
      expect(original).not.toBe('')
      const solarized = editor.getByRole('button', { name: 'Solarized', exact: true })
      await expect(solarized).toHaveAttribute('aria-pressed', 'false')
      await solarized.click()
      await editor.getByRole('button', { name: /^(Save|确定)$/ }).click()
      await expect(editor.getByText(/^(Settings saved|设置已保存)$/)).toBeVisible()
      await isolatedReads(editor.reload(), visitor.reload())
      await expect(solarized).toHaveAttribute('aria-pressed', 'true')
      const confirmed = await editor
        .locator('html')
        .evaluate((el) => getComputedStyle(el).getPropertyValue('--color-primary-custom').trim())
      expect(confirmed).not.toBe(original)
      expect(confirmed).not.toBe('')
      await expect.poll(color).toBe(confirmed)
    },
  )
})

test.describe('limited admin', () => {
  test.use({ seedRoles: ['limited'] })

  test(
    'a limited admin cannot persist the same theme change',
    { annotation: { type: 'e2e-key', description: 'workspace.appearance.denied' } },
    async ({ users, sites }) => {
      const limited = await users.open('limited')
      const owner = await users.open('owner')
      const url = `${sites.workspace}/${users.community}/appearance/theme`
      await visitSignedIn(owner, url)
      const saved = owner.getByRole('button', { name: 'Solarized', exact: true })
      await expect(saved).toHaveAttribute('aria-pressed', 'false')
      const attemptedOperations: string[] = []
      limited.on('request', (request) => {
        if (new URL(request.url()).pathname === '/graphql') {
          attemptedOperations.push(request.postData() || '')
        }
      })
      await limited.goto(`${url}?lang=en`)
      await expect(
        limited.getByRole('heading', { name: 'You do not have access to this Workspace section' }),
      ).toBeVisible()
      await expect(limited.getByRole('button', { name: 'Solarized', exact: true })).toHaveCount(0)
      expect(attemptedOperations.some((operation) => operation.includes('SelectThemePreset'))).toBe(
        false,
      )
      await owner.reload()
      await expect(saved).toHaveAttribute('aria-pressed', 'false')
    },
  )
})

test(
  'an owner can discard the unsaved appearance preview',
  { annotation: { type: 'e2e-key', description: 'workspace.appearance.discard' } },
  async ({ users, sites }) => {
    const owner = await users.open('owner')
    await visitSignedIn(owner, `${sites.workspace}/${users.community}/appearance/theme`)
    const alternative = owner.getByRole('button', { name: 'Solarized', exact: true })
    await expect(alternative).toHaveAttribute('aria-pressed', 'false')
    await alternative.click()
    await expect(alternative).toHaveAttribute('aria-pressed', 'true')
    await owner.getByRole('button', { name: /^(Cancel|取消)$/ }).click()
    await expect(alternative).toHaveAttribute('aria-pressed', 'false')
    await owner.reload()
    await expect(alternative).toHaveAttribute('aria-pressed', 'false')
  },
)
