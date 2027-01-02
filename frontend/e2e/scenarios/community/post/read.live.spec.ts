import { expect, test } from '../../../fixtures/users'

test.use({ siteApps: ['community'] })

test(
  'a guest can open a seeded Post preview and revisit its public detail',
  { annotation: { type: 'e2e-key', description: 'community.post.read' } },
  async ({ page, sites }) => {
    await page.goto(`${sites.community}/home/post`)
    const post = page.getByRole('link', { name: '如何优化接口响应时间', exact: true })
    const href = await post.getAttribute('href')
    expect(href).toMatch(/^\/home\/post\/\d+$/)
    await post.click()
    const body = page.getByTestId('article-body')
    await expect(body).toBeVisible()
    const text = (await body.innerText()).trim()
    expect(text.length).toBeGreaterThan(0)
    await page.goto(new URL(href!, sites.community).href)
    await expect(body).toHaveText(text)
  },
)
