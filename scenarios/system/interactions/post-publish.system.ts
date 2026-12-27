import assert from 'node:assert/strict'
import { print } from 'graphql'
import type { LocalContext } from '../../support/environment/runner.ts'

export const key = 'post.publish.local-readback'
export const environment = 'local'
export const steps = ['publish', 'guest-readback']

type Step = (name: string, assertion: () => Promise<void>) => Promise<void>

/** 发布走 Seed 的正式命令，独立访客从公开列表回读同一篇文章。 */
export async function run(step: Step, context: LocalContext) {
  const title = 'System publication'
  let articleId: string | undefined
  await step('publish', async () => {
    const result = await context.publishPost('published', title, 'Public System publication')
    assert.ok(result.articleId)
    assert.ok(result.snapshotId)
    articleId = result.articleId
  })
  await step('guest-readback', async () => {
    const { PagedPostsDocument } =
      await import('../../../frontend/core/lib/graphql/generated/graphql.ts')
    const guest = await context.actor('guest')
    const { postPage } = await guest.graphql<{
      postPage: { entries: { id: string; innerId: string; title: string }[] }
    }>(print(PagedPostsDocument), { filter: { community: context.community }, thread: 'POST' })
    const items = postPage.entries.filter((item) => item.id === articleId)
    assert.equal(items.length, 1)
    assert.ok(items[0].innerId)
    assert.equal(items[0].title, title)
  })
}
