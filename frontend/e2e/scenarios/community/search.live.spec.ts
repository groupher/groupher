import { randomUUID } from 'node:crypto'

import type { Page } from '@playwright/test'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
} from '../../../../packages/contracts/src/auth'
import { preparePostList, publishPost } from '../../fixtures/publisher'
import { expect, test } from '../../fixtures/users'

test.skip(process.env.SCENARIO_INBOX !== '1', 'Requires isolated search ownership')

async function search(page: Page, title: string) {
  await page.getByTestId('search-box').click()
  const input = page.getByRole('searchbox', { name: '搜索内容' })
  await input.fill(title)
  const response = page.waitForResponse(
    (res) =>
      res.url().endsWith('/graphql') &&
      Boolean(res.request().postData()?.includes('query SearchOwnedArticles')),
  )
  await page.getByRole('button', { name: '搜索', exact: true }).click()
  const payload = await (await response).json()
  expect(payload.errors).toBeUndefined()
  return payload.data.searchOwnedArticles.entries
}

test.use({ siteApps: ['community'] })

test(
  'public article search uses the current binding and excludes withdrawn articles',
  { annotation: { type: 'e2e-key', description: 'community.search.owned-articles' } },
  async ({ users, sites }) => {
    const owner = await users.open('owner')
    await preparePostList(owner, sites.community, users.community)
    const { title, snapshot } = await publishPost(owner, users.community)
    await owner.reload()
    const href = await owner.getByRole('link', { name: title, exact: true }).getAttribute('href')
    expect(href).toMatch(/\/post\/\d+$/)
    const article = { community: users.community, thread: 'POST', innerId: href!.split('/').pop()! }

    await expect
      .poll(
        async () => {
          const entries = await search(owner, title)
          await owner.keyboard.press('Escape')
          return entries.map((hit: { id: string }) => hit.id)
        },
        { timeout: 60_000, intervals: [500, 1000, 2000] },
      )
      .toContain(snapshot.articleId)

    const entries = await search(owner, title)
    expect(entries).toContainEqual(
      expect.objectContaining({ id: snapshot.articleId, path: article }),
    )
    await expect(
      owner.getByRole('dialog').getByRole('link', { name: new RegExp(title) }),
    ).toHaveAttribute('href', href!)
    await owner.keyboard.press('Escape')
    const result = await owner.evaluate(
      async ({ article, commandId, csrf, value }) => {
        const response = await fetch('/graphql', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', [csrf]: value },
          body: JSON.stringify({
            query:
              'mutation SearchWithdraw($article: ArticlePathInput!, $commandId: ID!) { trashArticle(article: $article, commandId: $commandId) { id } }',
            variables: { article, commandId },
          }),
        })
        return response.json()
      },
      {
        article,
        commandId: randomUUID(),
        csrf: GROUPHER_AUTH_CSRF_HEADER,
        value: GROUPHER_AUTH_CSRF_VALUE,
      },
    )
    expect(result.errors).toBeUndefined()
    expect(result.data.trashArticle.id).toBeTruthy()
    await owner.reload()
    expect(await search(owner, title)).toEqual([])
    await expect(owner.getByText('没有匹配的内容')).toBeVisible()
  },
)
