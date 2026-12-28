import { randomUUID } from 'node:crypto'

import { expect, type Page } from '@playwright/test'

import type { TContentPublishCommand } from '../../../packages/contracts/src/content-publish'
import {
  type CreateAndPublishArticleMutation,
  UpdateDashboardBaseInfoDocument,
} from '../../core/lib/graphql/generated/graphql'
import { updateDashboard } from './dashboard'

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
  const snapshot: NonNullable<CreateAndPublishArticleMutation['createAndPublishArticle']> =
    await publish(page, {
      commandId: randomUUID(),
      action: 'article.create_and_publish',
      target: { community, thread: 'post' },
      payload: { title, tagIds: [], content: { format: 'markdown', markdown } },
    })
  return { title, markdown, snapshot }
}

/** Post list layouts display the community homepage in their sidebar. */
export async function preparePostList(owner: Page, site: string, community: string) {
  const homepage = new URL(`/${community}/about`, site).href
  await owner.goto(homepage)
  await updateDashboard(owner, UpdateDashboardBaseInfoDocument, { community, homepage })
  await owner.goto(new URL(`/${community}/post`, site).href)
  await expect(owner.getByRole('link', { name: homepage, exact: true })).toHaveAttribute(
    'href',
    homepage,
  )
}
