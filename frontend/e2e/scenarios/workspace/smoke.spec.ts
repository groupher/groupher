import { type Page, expect, test } from '@playwright/test'

const workspaceOrigin =
  process.env.E2E_BASE_URL ??
  `http://ws.groupher.localhost:${process.env.WORKSPACE_E2E_PORT ?? '3103'}`

function workspaceApiRequest(path: string) {
  const url = new URL(path, workspaceOrigin)
  const headers = { Host: url.host }
  // Playwright's Node API client does not use Chromium's localhost resolution.
  if (url.hostname === 'ws.groupher.localhost' && !process.env.E2E_BASE_URL) {
    url.hostname = '127.0.0.1'
  }
  return { url: url.href, headers }
}

const authenticateWorkspace = async (page: Page): Promise<void> => {
  await page.context().addCookies([
    {
      name: 'groupher-auth.token',
      value: 'workspace-smoke-token',
      url: workspaceOrigin,
    },
  ])
}

test('content publish API is owned by Workspace and rejects unauthenticated JSON', async ({
  request,
}) => {
  const { url, headers } = workspaceApiRequest('/api/content/publish')
  const response = await request.post(url, {
    headers,
    data: {},
  })

  expect(response.status()).toBe(401)
  expect(response.headers()['content-type']).toContain('application/json')
  await expect(response.json()).resolves.toMatchObject({
    error: { code: 'unauthorized' },
    ok: false,
  })
})

test('slugify API is owned by the Workspace host', async ({ request }) => {
  const { url, headers } = workspaceApiRequest('/api/utils/slugify')
  const response = await request.post(url, {
    headers,
    data: { value: 'Page 1 中文' },
  })

  expect(response.status()).toBe(200)
  expect(response.headers()['content-type']).toContain('application/json')
  await expect(response.json()).resolves.toEqual({
    ok: true,
    slug: 'page-1-zhong-wen',
  })
})

test('TanStack Workspace overview renders', async ({ page }) => {
  await authenticateWorkspace(page)
  await page.goto('/home/overview')
  await expect(page).toHaveURL(/\/home\/overview/)
  await expect(page.getByTestId('dashboard-overview-title')).toBeVisible()
})

test('dark wallpaper editor selects the dark SSR draft before hydration', async ({ page }) => {
  await authenticateWorkspace(page)
  await page.emulateMedia({ colorScheme: 'dark' })
  await page.route('**/*', async (route) => {
    if (route.request().resourceType() === 'script') await route.abort()
    else await route.continue()
  })

  const response = await page.goto('/home/appearance/wallpaper', {
    waitUntil: 'domcontentloaded',
  })
  const ssrHtml = await response?.text()
  const prePaintIndex = ssrHtml?.indexOf("document.documentElement.setAttribute('data-theme'") ?? -1
  const headEndIndex = ssrHtml?.indexOf('</head>') ?? -1
  const bodyIndex = ssrHtml?.indexOf('<body') ?? -1

  expect(prePaintIndex).toBeGreaterThan(-1)
  expect(headEndIndex).toBeGreaterThan(prePaintIndex)
  expect(bodyIndex).toBeGreaterThan(headEndIndex)

  const preview = page.locator('[data-wallpaper-editor-preview]')
  const light = preview.locator('[data-wallpaper-editor-theme="light"]')
  const dark = preview.locator('[data-wallpaper-editor-theme="dark"]')

  await expect(preview).toBeAttached()
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
  await expect(light).toHaveCSS('opacity', '0')
  await expect(dark).toHaveCSS('opacity', '1')
  await expect(dark).not.toHaveCSS('background-image', 'none')
})
