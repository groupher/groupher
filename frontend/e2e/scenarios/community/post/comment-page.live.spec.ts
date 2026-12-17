import { randomUUID } from 'node:crypto'

import type { Page } from '@playwright/test'

import { ANCHOR } from '../../../../core/constant/dom'
import { UpdateDashboardPagiModeDocument } from '../../../../core/lib/graphql/generated/graphql'
import { visitSignedIn } from '../../../fixtures/account-menu'
import { measureCommentTurn } from '../../../fixtures/comment-page-sql'
import { updateDashboard } from '../../../fixtures/dashboard'
import { preparePostList, publish, publishPost } from '../../../fixtures/publisher'
import { expect, test } from '../../../fixtures/users'

const size = 20
const commentIds = (page: Page) =>
  page
    .locator(`#${ANCHOR.COMMENTS_ID} [id^="comment-"]`)
    .evaluateAll((rows) => rows.map(({ id }) => id.slice('comment-'.length)))

test(
  'guest and member comment page turns retain page and viewer SQL evidence',
  { annotation: { type: 'e2e-key', description: 'community.post.comment-page' } },
  async ({ users, sites, page: guest }, testInfo) => {
    test.setTimeout(180_000)
    const community = users.community
    await users.grantGlobal('owner', 'community.update')
    const owner = await users.open('owner')
    const member = await users.open('member')
    await preparePostList(owner, sites.community, community)
    const { title } = await publishPost(owner, community)
    await owner.reload()
    const href = await owner.getByRole('link', { name: title, exact: true }).getAttribute('href')
    expect(href).toMatch(/\/post\/\d+$/)
    const detail = new URL(href!, sites.community).href
    const article = { community, thread: 'POST' as const, innerId: href!.split('/').pop()! }
    const fixtures: string[] = []

    for (let index = 0; index <= size; index++) {
      const result = await publish(owner, {
        action: 'comment.create',
        commandId: randomUUID(),
        target: { article },
        payload: { content: { format: 'markdown', markdown: `Pagination fixture ${index + 1}` } },
      })
      fixtures.push(String(result.comment.innerId))
    }
    expect(new Set(fixtures).size).toBe(size + 1)

    await guest.setExtraHTTPHeaders({ 'x-groupher-scenario-trace': '1' })
    await member.setExtraHTTPHeaders({ 'x-groupher-scenario-trace': '1' })
    const observations = []
    try {
      for (const mode of ['offset', 'cursor'] as const) {
        if (mode === 'cursor') {
          await updateDashboard(owner, UpdateDashboardPagiModeDocument, {
            community,
            mode: 'LOAD_MORE',
            mobileMode: 'LOAD_MORE',
            expectedRevision: 0,
          })
        }

        for (const [identity, page] of [
          ['guest', guest],
          ['member', member],
        ] as const) {
          if (identity === 'member') await visitSignedIn(page, detail)
          else await page.goto(detail)
          await expect(page.locator('html')).toHaveAttribute('data-hydrated', 'true')
          const comments = page.locator(`#${ANCHOR.COMMENTS_ID}`)
          const action = comments.getByRole('button', {
            name: mode === 'offset' ? '下一页' : '加载更多',
            exact: true,
          })
          await expect(action).toBeEnabled()
          await expect.poll(async () => (await commentIds(page)).length).toBe(size)
          // Let initial reads finish before observing the user action.
          await page.waitForLoadState('networkidle')
          const first = await commentIds(page)
          const evidence = await measureCommentTurn(page, async () => {
            await action.click()
            await expect
              .poll(async () => (await commentIds(page)).length)
              .toBe(mode === 'offset' ? 1 : size + 1)
          })
          const next = await commentIds(page)
          if (mode === 'cursor') expect(next.slice(0, size)).toEqual(first)
          const all = mode === 'offset' ? [...first, ...next] : next
          expect([...all].sort()).toEqual([...fixtures].sort())

          observations.push({
            identity,
            mode,
            firstSize: first.length,
            nextSize: all.length - first.length,
            ...evidence,
          })
          expect(evidence.operations.map(({ name }) => name)).not.toContain('ContentReviewNotice')
          const reads = evidence.operations.filter(({ name }) => name === 'PagedComments')
          expect(reads).toHaveLength(1)
          expect(reads[0].succeeded).toBe(true)
          expect(reads[0].configRevision).toBe(mode === 'offset' ? 0 : 1)
          if (mode === 'offset') expect(reads[0].offsetPage).toBe(2)
          else expect(reads[0].afterCursor).toBe(true)
          const viewers = evidence.operations.filter(({ name }) => name === 'CommentViewerStates')
          expect(viewers.map(({ viewerIds }) => viewerIds)).toEqual(identity === 'guest' ? [] : [1])
          expect(viewers.every(({ succeeded }) => succeeded)).toBe(true)
        }
      }
    } finally {
      await testInfo.attach('comment.page', {
        contentType: 'application/json',
        body: JSON.stringify({ observations }),
      })
    }
  },
)
