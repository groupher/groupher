import { randomUUID } from 'node:crypto'

import { expect, type Page } from '@playwright/test'

import type { TContentPublishCommand } from '../../../packages/contracts/src/content-publish'

/** The same-origin frontend endpoint takes its user identity from the browser cookie. */
export async function publish(page: Page, command: TContentPublishCommand) {
  const result = await page.evaluate(async (input) => {
    const response = await fetch('/api/content/publish', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(input),
    })
    return { status: response.status, payload: await response.json() }
  }, command)
  expect(result.status, JSON.stringify(result.payload.error)).toBe(200)
  expect(result.payload.ok).toBe(true)
  return result.payload.result
}

export async function publishPost(page: Page, community: string) {
  const title = `Discussion ${community}`
  const markdown = `Published body for ${community}`
  await publish(page, {
    commandId: randomUUID(),
    action: 'article.create_and_publish',
    target: { community, thread: 'post' },
    payload: { title, tagIds: [], content: { format: 'markdown', markdown } },
  })
  return { title, markdown }
}

/** Post list layouts display the community homepage in their sidebar. */
export async function preparePostList(owner: Page, site: string, community: string) {
  const homepage = new URL(`/${community}/about`, site).href
  const response = await owner.request.post(new URL('/api/graphql', site).href, {
    data: {
      query: `mutation SetScenarioHomepage($community: String!, $commandId: ID!, $homepage: String!) {
        updateDashboardBaseInfo(community: $community, commandId: $commandId, homepage: $homepage) {
          baseInfo { homepage }
        }
      }`,
      variables: { community, commandId: randomUUID(), homepage },
    },
  })
  expect(response.status()).toBe(200)
  const payload = await response.json()
  expect(payload.errors).toBeUndefined()
  expect(payload.data.updateDashboardBaseInfo.baseInfo.homepage).toBe(homepage)
}
