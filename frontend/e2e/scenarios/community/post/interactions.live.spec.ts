import { randomUUID } from 'node:crypto'

import type { Page } from '@playwright/test'

import { UpdateDashboardLayoutDocument } from '../../../../core/lib/graphql/generated/graphql'
import { visitSignedIn } from '../../../fixtures/account-menu'
import { updateDashboard } from '../../../fixtures/dashboard'
import { preparePostList, publish, publishPost } from '../../../fixtures/publisher'
import { expect, test } from '../../../fixtures/users'

test('two users publish a Post, comment and reply through Publisher; a guest reads the thread', async ({
  users,
  sites,
  page: guest,
}) => {
  const author = await users.open('owner')
  const reader = await users.open('member')
  const community = users.community
  const list = `${sites.community}/${community}/post`
  await preparePostList(author, sites.community, community)
  const { title, markdown } = await publishPost(author, community)
  await reader.goto(list)
  const link = reader.getByRole('link', { name: title, exact: true })
  const href = await link.getAttribute('href')
  expect(href).toMatch(/\/post\/\d+$/)
  const detail = new URL(href!, sites.community).href
  await reader.goto(detail)
  await expect(reader.getByTestId('article-body')).toHaveText(markdown)
  const article = { community, thread: 'POST', innerId: href!.split('/').pop()! }
  const question = `Reader question for ${community}`
  const answer = `Author reply for ${community}`
  const result = await publish(reader, {
    action: 'comment.create',
    commandId: randomUUID(),
    target: { article },
    payload: { content: { format: 'markdown', markdown: question } },
  })
  const parentId = String(result.comment.innerId)
  expect(parentId).toMatch(/^[1-9]\d*$/)
  await visitSignedIn(author, detail)
  await expect(author.locator(`#comment-${parentId}`)).toContainText(question)
  await publish(author, {
    action: 'comment.create',
    commandId: randomUUID(),
    target: { article, parentId },
    payload: { content: { format: 'markdown', markdown: answer } },
  })
  await guest.goto(detail)
  const thread = guest.locator(`#comment-${parentId}`)
  await expect(thread).toContainText(question)
  await thread.getByRole('button', { name: /展开回复|Expand replies/i }).click()
  await expect(thread).toContainText(answer)
  const comment = author.locator(`#comment-${parentId}`)
  await comment.getByTestId('emotion-picker').getByRole('button').click()
  await author.getByText('感谢', { exact: true }).click()
  const authorHeart = comment.getByTestId('emotion-HEART')
  const guestHeart = thread.getByTestId('emotion-HEART')
  await expect(authorHeart).toHaveText('1')
  await expect(async () => {
    await guest.reload()
    await expect(guestHeart).toHaveText('1', { timeout: 1500 })
  }).toPass({ timeout: 20000 })
  await visitSignedIn(author, detail)
  await authorHeart.click()
  await expect(authorHeart).toHaveCount(0)
  await expect(async () => {
    await guest.reload()
    await expect(thread).toContainText(question)
    await expect(guestHeart).toHaveCount(0)
  }).toPass({ timeout: 20000 })
})

test('a member adds and removes a vote, and a separate guest reads each count', async ({
  users,
  sites,
  page: guest,
}) => {
  const owner = await users.open('owner')
  const member = await users.open('member')
  const list = `${sites.community}/${users.community}/post`
  await preparePostList(owner, sites.community, users.community)
  await updateDashboard(owner, UpdateDashboardLayoutDocument, {
    community: users.community,
    postLayout: 'MINIMAL',
  })
  const { title } = await publishPost(owner, users.community)
  await visitSignedIn(member, list)
  await guest.goto(list)
  const voteForPost = (page: Page) =>
    page
      .getByRole('article')
      .filter({ has: page.getByRole('link', { name: title, exact: true }) })
      .getByTestId('upvote')
  const memberVote = voteForPost(member)
  const guestVote = voteForPost(guest)
  await expect(guestVote).toHaveText('0')
  for (const count of ['1', '0']) {
    await memberVote.click()
    await expect(memberVote).toHaveText(count)
    await expect(async () => {
      await guest.reload()
      await expect(guestVote).toHaveText(count, { timeout: 1500 })
    }).toPass({ timeout: 20000 })
    await visitSignedIn(member, list)
    await expect(memberVote).toHaveText(count)
  }
})
