import { randomUUID } from 'node:crypto'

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
  await author.goto(list)
  const { title, markdown } = await publishPost(author, community)
  await reader.goto(list)
  const link = reader.getByRole('link', { name: title, exact: true })
  const href = await link.getAttribute('href')
  expect(href).toMatch(/\/post\/\d+$/)
  const detail = new URL(href!, sites.community).href
  await reader.goto(detail)
  await expect(reader.getByTestId('article-body')).toHaveText(markdown)
  const article = { community, thread: 'post', innerId: href!.split('/').pop()! }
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
  await author.goto(detail)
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
  // The existing emotion picker uses the generic icon button's placeholder name.
  const comment = author.locator(`#comment-${parentId}`)
  await comment.getByRole('button', { name: 'TODO', exact: true }).click()
  await author.getByRole('button', { name: '感谢', exact: true }).click()
  const heart = 'button:has(img[src$="/emotion/heart.png"])'
  await expect(comment.locator(heart)).toHaveText('1')
  await expect(async () => {
    await guest.reload()
    await expect(thread.locator(heart)).toHaveText('1', { timeout: 1500 })
  }).toPass({ timeout: 20000 })
  await author.reload()
  await comment.locator(heart).click()
  await expect(comment.locator(heart)).toHaveCount(0)
  await expect(async () => {
    await guest.reload()
    await expect(thread).toContainText(question)
    await expect(thread.locator(heart)).toHaveCount(0)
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
  await owner.goto(list)
  const { title } = await publishPost(owner, users.community)
  await member.goto(list)
  const href = await member.getByRole('link', { name: title, exact: true }).getAttribute('href')
  const detail = new URL(href!, sites.community).href
  await member.goto(detail)
  await guest.goto(detail)
  const memberVote = member.locator('div[data-testid="upvote"] > button').first()
  const guestVote = guest.locator('div[data-testid="upvote"] > button').first()
  await expect(guestVote).toHaveText('0')
  for (const count of ['1', '0']) {
    await memberVote.click()
    await expect(memberVote).toHaveText(count)
    await expect(async () => {
      await guest.reload()
      await expect(guestVote).toHaveText(count, { timeout: 1500 })
    }).toPass({ timeout: 20000 })
    await member.reload()
    await expect(memberVote).toHaveText(count)
  }
})
