import { expect, test } from 'bun:test'

import { parse } from 'graphql'

import { GraphQLRejection } from '../../support/actors/actor.ts'
import type { LocalContext } from '../../support/environment/runner.ts'
import { run, steps } from './post-upvote.system.ts'

function fixture(fault: string) {
  const path = { community: 'fixture', innerId: '1', thread: 'POST' }
  let voted = false
  let revision = 0
  const commands = new Set<string>()
  const context = {
    community: path.community,
    publishPost: async () => ({ articleId: 'article', snapshotId: 'snapshot' }),
    actor: async (alias: string) => ({
      alias,
      close() {},
      async graphql(query: string, variables: { commandId: string }) {
        const op = parse(query).definitions.find((node) => node.kind === 'OperationDefinition')
        const name = op?.name?.value
        if (name === 'PagedPosts')
          return {
            postPage: {
              entries: [{ id: fault === 'publication' ? 'other' : 'article', innerId: '1' }],
            },
          }
        if (name === 'ArticleStats')
          return {
            articleStats: [
              {
                ...path,
                interactionRevision: revision,
                upvotesCount: Number(voted),
              },
            ],
          }
        const state = {
          ...path,
          interactionRevision: revision,
          viewerHasUpvoted: voted && (alias === 'member' || fault === 'leak'),
          publishedViewerHasUpvoted: voted && alias === 'member',
          publishedUpvotesCount: Number(voted),
        }
        if (name === 'ArticleInteractionStates') return { articleInteractionStates: [state] }
        if (alias === 'guest') throw new GraphQLRejection(fault === 'guest' ? 4102 : 4301)
        const replay = commands.has(variables.commandId)
        commands.add(variables.commandId)
        voted = name === 'UpvotePost'
        if (!replay || fault === 'repeat') revision++
        return {
          [voted ? 'upvotePost' : 'undoUpvotePost']: {
            commandId: variables.commandId,
            reactionOutcome: 'CHANGED',
            interactionState: { ...state, viewerHasUpvoted: voted },
          },
        }
      },
    }),
  } as unknown as LocalContext
  const seen: string[] = []
  const execute = () =>
    run(
      async (name, check) => {
        seen.push(name)
        await check()
      },
      context,
      async (article, community) => {
        expect(article).toBe('article')
        expect(community).toBe(path.community)
        if (fault === 'drain') throw new Error('排空检查失败')
      },
    )
  return { execute, seen, commands }
}

test('离线合同夹具按实际文档登记步骤，同一操作重用命令 ID', async () => {
  const { execute, seen, commands } = fixture('')
  await execute()
  expect(seen).toEqual(steps)
  expect(commands.size).toBe(2)
})

test('读者找不到 Seed 发布的 Post 时停在发布步骤，不发送点赞命令', async () => {
  const { execute, seen, commands } = fixture('publication')
  await expect(execute()).rejects.toThrow()
  expect(seen).toEqual(['published-post'])
  expect(commands.size).toBe(0)
})

test('错误拒绝码、私有状态串用及重放重复计数不能通过', async () => {
  for (const fault of ['guest', 'leak', 'repeat', 'drain']) {
    const { execute } = fixture(fault)
    await expect(execute()).rejects.toThrow()
  }
})
