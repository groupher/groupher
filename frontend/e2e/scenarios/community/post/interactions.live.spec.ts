import { randomUUID } from 'node:crypto'

import type { Page } from '@playwright/test'
import { print } from 'graphql'

import {
  PagedCommentsDocument,
  type PagedCommentsQuery,
  UpdateDashboardLayoutDocument,
} from '../../../../core/lib/graphql/generated/graphql'
import { updateDashboard } from '../../../fixtures/dashboard'
import { isolatedReads } from '../../../fixtures/isolated-reads'
import { data } from '../../../fixtures/member-graphql'
import { observe } from '../../../fixtures/observation'
import { expect, test } from '../../../fixtures/users'
import { voteRoundtrip } from '../../../fixtures/vote-roundtrip'
import {
  visit,
  refresh,
  visitSignedIn,
  preparePostList,
  publish,
  publishPost,
} from '../../browser-phase'

test.use({ siteApps: ['community'] })

test(
  'two users publish a Post, comment and reply through Publisher; a guest reads the thread',
  {
    annotation: [
      { type: 'e2e-key', description: 'community.post.discussion' },
      ...['post.publish', 'post.detail', 'comment.create', 'comment.reply', 'comment.emotion'].map(
        (description) => ({ type: 'scenario-step', description }),
      ),
    ],
  },
  async ({ users, sites, page: guest }) => {
    const author = await users.open('owner')
    const reader = await users.open('member')
    const community = users.community
    const list = `${sites.community}/${community}/post`
    await preparePostList(author, sites.community, community)
    const { detail, article } = await observe('post.publish', async () => {
      const { title, markdown } = await publishPost(author, community)
      await visit(reader, list)
      const link = reader.getByRole('link', { name: title, exact: true })
      const href = await link.getAttribute('href')
      expect(href).toMatch(/\/post\/\d+$/)
      const detail = new URL(href!, sites.community).href
      await observe('post.detail', async () => {
        await visit(reader, detail)
        await expect(reader.getByTestId('article-body')).toHaveText(markdown)
      })
      return { detail, article: { community, thread: 'POST', innerId: href!.split('/').pop()! } }
    })
    const question = `Reader question for ${community}`
    const answer = `Author reply for ${community}`
    const parentId = await observe('comment.create', async () => {
      const result = await publish(reader, {
        action: 'comment.create',
        commandId: randomUUID(),
        target: { article },
        payload: { content: { format: 'markdown', markdown: question } },
      })
      const id = String(result.comment.innerId)
      expect(id).toMatch(/^[1-9]\d*$/)
      await visitSignedIn(author, detail)
      await expect(author.locator(`#comment-${id}`)).toContainText(question)
      return id
    })
    const thread = guest.locator(`#comment-${parentId}`)
    await observe('comment.reply', async () => {
      await publish(author, {
        action: 'comment.create',
        commandId: randomUUID(),
        target: { article, parentId },
        payload: { content: { format: 'markdown', markdown: answer } },
      })
      await visit(guest, detail)
      await expect(thread).toContainText(question)
      await thread.getByRole('button', { name: /展开回复|Expand replies/i }).click()
      await expect(thread).toContainText(answer)
    })
    await observe('comment.emotion', async () => {
      const comment = author.locator(`#comment-${parentId}`)
      await comment.getByTestId('emotion-picker').getByRole('button').click()
      await author.getByText('感谢', { exact: true }).click()
      const authorHeart = comment.getByTestId('emotion-HEART')
      const guestHeart = thread.getByTestId('emotion-HEART')
      // 访客刷新后先等评论挂载，避免把尚未渲染的按钮误判为撤销成功。
      const refreshGuestComment = async () => {
        await refresh(guest)
        await expect(guest.locator('html')).toHaveAttribute('data-hydrated', 'true')
        await expect(thread).toContainText(question)
      }
      await expect(authorHeart).toHaveText('1')
      await expect(async () => {
        await refreshGuestComment()
        await expect(guestHeart).toHaveText('1', { timeout: 1500 })
      }).toPass({ timeout: 20000 })

      // 公开计数确认后才重载作者页，撤销依赖本次加载的私有 viewer 状态。
      const [viewer] = await Promise.all([
        author.waitForResponse((response) => {
          const request = response.request()
          if (request.method() !== 'POST' || new URL(response.url()).pathname !== '/graphql')
            return false
          const body = request.postDataJSON()
          return (
            body?.query?.includes('query CommentViewerStates') &&
            body.variables?.article?.community === community &&
            String(body.variables.article.innerId) === article.innerId &&
            body.variables.commentInnerIds?.includes(parentId)
          )
        }),
        visitSignedIn(author, detail),
      ])
      expect(viewer.ok()).toBe(true)
      const payload = await viewer.json()
      expect(payload.errors).toBeUndefined()
      expect(payload.data.commentViewerStates).toContainEqual(
        expect.objectContaining({
          innerId: parentId,
          emotions: expect.arrayContaining([
            expect.objectContaining({ type: 'HEART', viewerHasReacted: true }),
          ]),
        }),
      )
      await authorHeart.click()
      await expect(authorHeart).toHaveCount(0)
      await expect(async () => {
        await refreshGuestComment()
        // 确认匿名读回包含目标评论及完整公开反应列表，再核对已挂载的操作区。
        const { commentPage } = await data<PagedCommentsQuery>(
          guest,
          print(PagedCommentsDocument),
          {
            article,
            mode: 'REPLIES',
          },
        )
        const target = [...commentPage.entries, ...commentPage.pinnedEntries].find(
          (entry) => entry.innerId === parentId,
        )
        // 公开列表省略零计数项，缺失或未加载的列表不能作为撤销证据。
        expect(target?.emotions).toEqual(expect.any(Array))
        expect(target?.emotions).not.toContainEqual(expect.objectContaining({ type: 'HEART' }))
        await expect(thread.getByTestId('emotion-picker')).toHaveCount(1, { timeout: 1500 })
        await expect(guestHeart).toHaveCount(0, { timeout: 1500 })
      }).toPass({ timeout: 20000 })
    })
  },
)

test(
  'a member adds and removes a vote, and a separate guest reads each count',
  {
    annotation: [
      { type: 'e2e-key', description: 'community.post.list.vote-roundtrip' },
      { type: 'scenario-step', description: 'post.upvote' },
      { type: 'scenario-step', description: 'post.undo-upvote' },
    ],
  },
  async ({ users, sites, page: guest }) => {
    const owner = await users.open('owner')
    const member = await users.open('member')
    const list = `${sites.community}/${users.community}/post`
    await preparePostList(owner, sites.community, users.community)
    await updateDashboard(owner, UpdateDashboardLayoutDocument, {
      community: users.community,
      postLayout: 'MINIMAL',
    })
    const { title } = await publishPost(owner, users.community)
    await isolatedReads(visitSignedIn(member, list), visit(guest, list))
    const voteForPost = (page: Page) =>
      page
        .getByRole('article')
        .filter({ has: page.getByRole('link', { name: title, exact: true }) })
        .getByTestId('upvote')
    const memberVote = voteForPost(member)
    const guestVote = voteForPost(guest)
    await voteRoundtrip({
      member,
      guest,
      memberVote,
      guestVote,
      entry: 'list',
      revisit: () => visitSignedIn(member, list),
    })
  },
)
