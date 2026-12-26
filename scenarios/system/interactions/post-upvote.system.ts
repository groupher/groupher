import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'

import { print } from 'graphql'

import { GraphQLRejection } from '../../support/actors/actor.ts'
import type { LocalContext } from '../../support/environment/runner.ts'

export const key = 'post.upvote.roundtrip'
export const environment = 'github'
export const seedUsers = ['member', 'reader']
export const steps = [
  'published-post',
  'guest-denied',
  'vote',
  'vote-replay',
  'vote-readback',
  'vote-drained-no-subscription',
  'undo',
  'undo-replay',
  'undo-readback',
  'drained-no-subscription',
]

type Step = (name: string, assertion: () => Promise<void>) => Promise<void>
type Actor = Awaited<ReturnType<LocalContext['actor']>>
type Path = { community: string; thread: 'POST'; innerId: string }
type State = Path & {
  interactionRevision: number
  viewerHasUpvoted: boolean
  publishedUpvotesCount: number
  publishedViewerHasUpvoted: boolean
}
type Stats = Path & { interactionRevision: number; upvotesCount: number }
type Confirmation = {
  commandId: string
  reactionOutcome: string
  interactionState: State
}

function checkPath(item: Path, article: Path) {
  assert.equal(item.community, article.community)
  assert.equal(item.thread, article.thread)
  assert.equal(item.innerId, article.innerId)
}

/** 固定同一篇 Post 的命令和读者，按真实已发布修订核对最终结果。 */
export async function run(
  step: Step,
  context: LocalContext,
  audit = async (articleId: string, community: string, phase: 'vote' | 'undo') =>
    (await import('./post-upvote-audit.ts')).assertDrained(articleId, community, phase),
) {
  const docs = await import('../../../frontend/core/lib/graphql/generated/graphql.ts')
  const page = print(docs.PagedPostsDocument)
  const stats = print(docs.ArticleStatsDocument)
  const states = print(docs.ArticleInteractionStatesDocument)
  const add = print(docs.UpvotePostDocument)
  const undo = print(docs.UndoUpvotePostDocument)
  const [member, reader, guest] = await Promise.all(
    ['member', 'reader', 'guest'].map((alias) => context.actor(alias)),
  )
  let publishedPath: Path | undefined
  let articleId: string | undefined
  await step('published-post', async () => {
    const published = await context.publishPost('published', 'System vote', 'Published post')
    articleId = published.articleId
    const { postPage } = await reader.graphql<{
      postPage: { entries: { id: string; innerId: string }[] }
    }>(page, { filter: { community: context.community }, thread: 'POST' })
    const matches = postPage.entries.filter((item) => item.id === articleId)
    assert.equal(matches.length, 1)
    assert.ok(matches[0].innerId)
    publishedPath = { community: context.community, thread: 'POST', innerId: matches[0].innerId }
  })
  assert.ok(publishedPath)
  const article = publishedPath

  const privateState = async (actor: Actor) => {
    const { articleInteractionStates } = await actor.graphql<{ articleInteractionStates: State[] }>(
      states,
      { paths: [article] },
    )
    assert.equal(articleInteractionStates.length, 1)
    const state = articleInteractionStates[0]
    checkPath(state, article)
    return state
  }
  const publicState = async (actor: Actor) => {
    const { articleStats } = await actor.graphql<{ articleStats: Stats[] }>(stats, {
      community: article.community,
      thread: article.thread,
      innerIds: [article.innerId],
    })
    assert.equal(articleStats.length, 1)
    checkPath(articleStats[0], article)
    return articleStats[0]
  }
  const initial = await privateState(member)
  assert.equal(initial.viewerHasUpvoted, false)
  assert.equal((await publicState(guest)).upvotesCount, 0)
  assert.equal((await privateState(reader)).viewerHasUpvoted, false)
  await step('guest-denied', async () => {
    await assert.rejects(
      guest.graphql(add, { article, commandId: randomUUID() }),
      (error) => error instanceof GraphQLRejection && error.code === 4301,
    )
    const after = await privateState(member)
    assert.equal(after.viewerHasUpvoted, false)
    assert.equal(after.interactionRevision, initial.interactionRevision)
    assert.equal((await publicState(guest)).upvotesCount, 0)
  })

  let previous = initial.interactionRevision
  for (const action of ['vote', 'undo'] as const) {
    const voted = action === 'vote'
    const document = voted ? add : undo
    const field = voted ? 'upvotePost' : 'undoUpvotePost'
    const variables = { article, commandId: randomUUID() }
    const revision = previous + 1
    const issue = async () => {
      const result = await member.graphql<Record<string, Confirmation>>(document, variables)
      const confirmation = result[field]
      assert.equal(confirmation.commandId, variables.commandId)
      assert.equal(confirmation.reactionOutcome, 'CHANGED')
      checkPath(confirmation.interactionState, article)
      assert.equal(confirmation.interactionState.viewerHasUpvoted, voted)
    }
    await step(action, async () => {
      await issue()
    })
    await step(action + '-replay', async () => {
      await issue()
    })
    await step(action + '-readback', async () => {
      const deadline = performance.now() + 45_000
      for (let attempt = 0; attempt < 8 && performance.now() < deadline; attempt++) {
        const [mine, other, publicView, readerView] = await Promise.all([
          privateState(member),
          privateState(reader),
          publicState(guest),
          publicState(reader),
        ])
        assert.equal(mine.viewerHasUpvoted, voted)
        assert.ok(mine.interactionRevision <= revision)
        assert.ok(other.interactionRevision <= revision)
        assert.equal(other.viewerHasUpvoted, false)
        assert.equal(other.publishedViewerHasUpvoted, false)
        if (
          mine.interactionRevision === revision &&
          other.interactionRevision === revision &&
          mine.publishedViewerHasUpvoted === voted &&
          mine.publishedUpvotesCount === Number(voted) &&
          other.publishedUpvotesCount === Number(voted) &&
          [publicView, readerView].every(
            (value) =>
              value.upvotesCount === Number(voted) && value.interactionRevision === revision,
          )
        ) {
          previous = revision
          return
        }
        if (attempt < 7) await delay(Math.min(250 * 2 ** attempt, 4000))
      }
      throw new Error('Post 投票公开状态未追平')
    })
    await step(voted ? 'vote-drained-no-subscription' : 'drained-no-subscription', async () => {
      assert.ok(articleId)
      await audit(articleId, context.community, action)
    })
  }
}
