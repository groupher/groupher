import { visitSignedIn } from '../../fixtures/account-menu'
import { expect, test } from '../../fixtures/users'

test(
  'the community Lord installs, copies, rotates and re-enables the Widget',
  { annotation: { type: 'e2e-key', description: 'workspace.widget-installation.configure' } },
  async ({ users, sites }) => {
    const page = await users.open('owner')
    await page
      .context()
      .grantPermissions(['clipboard-read', 'clipboard-write'], { origin: sites.workspace })
    await visitSignedIn(page, `${sites.workspace}/${users.community}/widgets?lang=en`)

    const origins = page.locator('textarea[name="origins"]')
    const enabled = page.locator('input[name="enabled"]')
    const save = page.getByRole('button', { name: 'Save installation' })
    const code = page.locator('pre code')
    await origins.fill('https://customer.example')
    await save.click()
    await expect(code).toContainText('data-widget-id="w_')
    const initial = await code.innerText()
    expect(initial).toMatch(/data-widget-id="w_[A-Za-z0-9_-]{22}"/)
    expect(initial).toMatch(
      /^<script defer src="[^"]+\/widget\/v1\.js" data-widget-id="[^"]+"><\/script>$/,
    )
    await page.getByRole('button', { name: 'Copy code' }).click()
    await expect.poll(() => page.evaluate(() => navigator.clipboard.readText())).toBe(initial)
    await page.reload()
    await expect(code).toHaveText(initial)
    await expect(origins).toHaveValue('https://customer.example')
    const theme = page.getByRole('combobox', { name: 'Theme', exact: true })
    const wallpaper = page.getByRole('combobox', { name: 'Wallpaper', exact: true })
    const preview = page.getByRole('figure', { name: 'Widget preview' })
    await theme.selectOption('dark')
    await wallpaper.selectOption('stone-green')
    await expect(preview).toHaveCSS('color-scheme', 'dark')
    await expect(preview.getByText('Widget preview')).toHaveCSS(
      'background-image',
      /stone-green\.svg/,
    )
    await save.click()
    await expect(page.getByRole('status')).toContainText('Installation saved')
    await page.reload()
    await expect(theme).toHaveValue('dark')
    await expect(wallpaper).toHaveValue('stone-green')
    await expect(code).toHaveText(initial)

    await page.getByRole('button', { name: 'Rotate ID' }).click()
    await expect(
      page
        .getByRole('alert')
        .filter({ hasText: /update VITE_GROUPHER_WIDGET_ID.*rebuild and deploy Landing/ }),
    ).toBeVisible()
    await page.getByRole('button', { name: 'Replace ID' }).click()
    await expect(page.getByRole('status')).toContainText('Copy the new code')
    await expect(code).not.toHaveText(initial)
    const rotated = await code.innerText()

    await enabled.uncheck()
    await save.click()
    await expect(page.getByText('Installation disabled.', { exact: false })).toBeVisible()
    await page.reload()
    await expect(enabled).not.toBeChecked()
    await enabled.check()
    await save.click()
    await expect(page.getByText('Installation saved.', { exact: true })).toBeVisible()
    await page.reload()
    await expect(enabled).toBeChecked()
    await expect(code).toHaveText(rotated)
  },
)
