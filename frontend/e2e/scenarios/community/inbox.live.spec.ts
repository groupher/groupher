import { randomUUID } from 'node:crypto'

import type { Page, Response } from '@playwright/test'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
  GROUPHER_AUTH_TOKEN_COOKIE,
} from '../../../../packages/contracts/src/auth'
import { inboxEvidence, privateEditEvidence } from '../../ci/inbox-evidence'
import { openAccountMenu, visitSignedIn } from '../../fixtures/account-menu'
import { preparePostList, publish, publishPost } from '../../fixtures/publisher'
import { expect, test } from '../../fixtures/users'

const scopes = {
  mentions: { field: 'pagedMentions', tab: /^(Mentions|提及)(?:\s*\d+)?$/ },
  notifications: { field: 'pagedNotifications', tab: /^(Notifications|通知)(?:\s*\d+)?$/ },
} as const

type Stream = keyof typeof scopes
type Row = { id: string; read: boolean; readRef: string | null }

async function graphql<T>(page: Page, query: string, variables: object = {}) {
  return (await page.evaluate(
    async ({ query, variables, csrf, value }) => {
      const response = await fetch('/graphql', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', [csrf]: value },
        body: JSON.stringify({ query, variables }),
      })
      return { status: response.status, body: await response.json() }
    },
    { query, variables, csrf: GROUPHER_AUTH_CSRF_HEADER, value: GROUPHER_AUTH_CSRF_VALUE },
  )) as {
    status: number
    body: { data?: T; errors?: Array<{ path?: string[]; extensions?: { code?: number } }> }
  }
}

async function data<T>(page: Page, query: string, variables: object = {}) {
  const response = await graphql<T>(page, query, variables)
  expect(response.status).toBe(200)
  const errors = (response.body.errors ?? []).map(({ path, extensions }) => ({
    path,
    code: extensions?.code,
  }))
  expect(errors, query.match(/(?:query|mutation) (\w+)/)?.[1]).toEqual([])
  expect(response.body.data).toBeTruthy()
  return response.body.data!
}

type Topic = {
  subscriptionId: string
  revision: number
  conditionId: string
  keyword: string
  field: string
  paused: boolean
}

async function updateDockerTopic(page: Page, community: string, current?: Topic) {
  const fields = 'subscriptionId revision conditionId keyword field paused'
  const mutation = `mutation InboxTopic($community: String!, $command: ID!, $action: CommunitySubscriptionAction!,
      $subscription: ID!, $revision: Int!, $condition: ID!, $keyword: String, $field: PostTopicField) {
      updatePostTopic(community: $community, commandId: $command, action: $action,
        subscriptionId: $subscription, revision: $revision, conditionId: $condition,
        keyword: $keyword, field: $field) {
        current { ${fields} }
        receipt { subscriptionId revision conditionId }
      }
    }`
  const variables = {
    community,
    command: randomUUID(),
    action: current ? 'PAUSE' : 'SELECT',
    subscription: current?.subscriptionId ?? '0',
    revision: current?.revision ?? 0,
    condition: current?.conditionId ?? '0',
    ...(current ? {} : { keyword: 'Docker', field: 'FULL_TEXT' }),
  }
  const result = await data<{
    updatePostTopic: {
      current: Topic[]
      receipt: Pick<Topic, 'subscriptionId' | 'revision' | 'conditionId'>
    }
  }>(page, mutation, variables)
  expect(await data(page, mutation, variables)).toEqual(result)
  expect(result.updatePostTopic.current).toHaveLength(1)
  const [topic] = result.updatePostTopic.current
  expect(topic).toMatchObject(result.updatePostTopic.receipt)
  expect(topic).toMatchObject({ keyword: 'Docker', field: 'FULL_TEXT', paused: !!current })
  expect(topic.revision).toBeGreaterThan(current?.revision ?? 0)
  const readback = await data<{ ownPostTopics: Topic[] }>(
    page,
    `query InboxTopics($community: String!) { ownPostTopics(community: $community) { ${fields} } }`,
    { community },
  )
  expect(readback.ownPostTopics).toEqual([topic])
  return topic
}

async function publishDockerEdit(
  owner: Page,
  community: string,
  snapshot: { articleId: string; snapshotId: string },
  login: string,
) {
  const { articleId, snapshotId } = snapshot
  const { forkSnapshot } = await data<{
    forkSnapshot: { workingCopy: { id: string; articleId: string; revision: number } }
  }>(
    owner,
    `mutation InboxFork($snapshot: ID!, $community: String!, $scope: ID!, $command: ID!) {
      forkSnapshot(snapshotId: $snapshot, community: $community, scopeType: "workspace",
        scopeId: $scope, commandId: $command) { workingCopy { id articleId revision } }
    }`,
    { snapshot: snapshotId, community, scope: randomUUID(), command: randomUUID() },
  )
  const work = forkSnapshot.workingCopy
  expect(work.articleId).toBe(articleId)
  const saved = await publish(owner, {
    action: 'article.working_copy.save',
    commandId: randomUUID(),
    target: { articleId, community, workingCopyId: work.id },
    revision: work.revision,
    payload: {
      content: {
        format: 'plate',
        value: [
          {
            type: 'p',
            children: [
              { text: 'Docker ' },
              { type: 'mention', key: `user:${login}`, children: [{ text: login }] },
            ],
          },
        ],
      },
    },
  })
  const mutation = `mutation InboxPublishEdit($article: ID!, $community: String!,
    $source: ArticleWorkingCopySourceInput!, $previous: ID!, $command: ID!) {
    publishArticle(articleId: $article, community: $community, source: $source,
      expectedPublicSnapshotId: $previous, commandId: $command) { snapshotId plainText }
  }`
  const variables = {
    article: articleId,
    community,
    source: { workingCopyId: work.id, revision: saved.revision },
    previous: snapshotId,
    command: randomUUID(),
  }
  const edited = await data<{ publishArticle: { snapshotId: string; plainText: string } }>(
    owner,
    mutation,
    variables,
  )
  const publishedAt = performance.now()
  expect(edited.publishArticle.snapshotId).not.toBe(snapshotId)
  expect(edited.publishArticle.plainText).toContain('Docker')
  expect(await data(owner, mutation, variables)).toEqual(edited)
  return { publishedAt, command: variables.command }
}

async function session(page: Page) {
  return (
    await data<{ sessionState: { isValid: boolean; user: { login: string } | null } }>(
      page,
      'query InboxSession { sessionState { isValid user { login } } }',
    )
  ).sessionState
}

async function entries(page: Page, stream: Stream) {
  const field = scopes[stream].field
  const result = await data<
    Record<string, { pending: boolean; continuation: string | null; entries: Row[] }>
  >(
    page,
    `query InboxStream($pagi: PagiInput!) {
      ${field}(pagi: $pagi) { pending continuation entries { id read readRef } }
    }`,
    { pagi: { cursor: { first: 20 } } },
  )
  return result[field]
}

async function settledEntries(page: Page, stream: Stream, count: number, timeout = 25_000) {
  let rows: Row[] = []
  await expect
    .poll(
      async () => {
        const result = await entries(page, stream)
        rows = result.entries
        return {
          pending: result.pending,
          hasNext: Boolean(result.continuation),
          size: rows.length,
        }
      },
      { timeout, intervals: [500, 1_000, 2_000, 5_000] },
    )
    .toEqual({ pending: false, hasNext: false, size: count })
  return rows
}

async function assertDenied(page: Page, query: string, variables: object) {
  const { status, body } = await graphql(page, query, variables)
  expect(status === 401 || status === 403 || Boolean(body.errors?.length)).toBe(true)
  expect(Object.values(body.data ?? {}).every((value) => value === null)).toBe(true)
}

const mark =
  'mutation InboxConfirm($reference: String!) { markRead(reference: $reference) { state affectedCount } }'
const detail = 'query InboxDetailCheck($id: ID!) { mailboxDetail(id: $id) { id read } }'

async function expectUnread(page: Page, mentions: number, notifications: number) {
  await expect
    .poll(async () => {
      const { me } = await data<{ me: { mailbox: object } }>(
        page,
        'query InboxSummaryCheck { me { mailbox { unreadMentionsCount unreadNotificationsCount } } }',
      )
      return me.mailbox
    })
    .toEqual({ unreadMentionsCount: mentions, unreadNotificationsCount: notifications })
}

test(
  'the inbox owner marks both real streams, then logs out and switches accounts',
  { annotation: { type: 'e2e-key', description: 'community.account.inbox-isolation' } },
  async ({ users, sites }) => {
    test.setTimeout(180_000)
    const home = new URL('/home/post', sites.community).href
    const owner = await users.open('owner')
    const recipient = await users.open('member', true)
    const limited = await users.open('limited', true)

    await visitSignedIn(limited, home)
    const limitedSession = await session(limited)
    expect(limitedSession.isValid).toBe(true)
    const limitedLogin = limitedSession.user?.login
    expect(limitedLogin).toBeTruthy()
    expect(await settledEntries(limited, 'mentions', 0)).toEqual([])
    expect(await settledEntries(limited, 'notifications', 0)).toEqual([])
    await expectUnread(limited, 0, 0)

    await visitSignedIn(recipient, home)
    const original = await session(recipient)
    expect(original.isValid).toBe(true)
    const login = original.user?.login
    expect(login).toBeTruthy()
    expect(await settledEntries(recipient, 'mentions', 0)).toEqual([])
    expect(await settledEntries(recipient, 'notifications', 0)).toEqual([])

    const preferences = await data<{ directPreferences: { enabled: boolean; generation: number } }>(
      recipient,
      'query InboxDefaults { directPreferences { enabled generation } }',
    )
    expect(preferences.directPreferences).toEqual({ enabled: true, generation: 0 })

    await preparePostList(owner, sites.community, users.community)
    const publisher = await session(owner)
    expect(publisher.isValid).toBe(true)
    const publisherLogin = publisher.user?.login
    expect(publisherLogin).toBeTruthy()
    const { title } = await publishPost(owner, users.community)
    await owner.reload()
    const href = await owner.getByRole('link', { name: title, exact: true }).getAttribute('href')
    expect(href).toMatch(/\/post\/\d+$/)
    const article = {
      community: users.community,
      thread: 'POST' as const,
      innerId: href!.split('/').pop()!,
    }
    const mentionCommand = randomUUID()
    await publish(owner, {
      action: 'comment.create',
      commandId: mentionCommand,
      target: { article },
      payload: {
        content: {
          format: 'plate',
          value: [
            {
              type: 'p',
              children: [
                { text: 'Inbox mention ' },
                { type: 'mention', key: `user:${login}`, children: [{ text: login }] },
              ],
            },
          ],
        },
      },
    })
    const parent = await publish(recipient, {
      action: 'comment.create',
      commandId: randomUUID(),
      target: { article },
      payload: { content: { format: 'markdown', markdown: 'Question for the author' } },
    })
    const parentId = String(parent.comment.innerId)
    expect(parentId).toMatch(/^[1-9]\d*$/)
    const reply = {
      action: 'comment.create',
      commandId: randomUUID(),
      target: { article, parentId },
      payload: { content: { format: 'markdown', markdown: 'Reply to the member' } },
    } as const
    const first = await publish(owner, reply)
    const replay = await publish(owner, reply)
    expect(replay.comment.innerId).toBe(first.comment.innerId)

    const references: Array<{ id: string; reference: string }> = []
    const streams = ['mentions', 'notifications'] as const
    const results = await Promise.allSettled(
      streams.map((stream) => settledEntries(recipient, stream, 1)),
    )
    const fixtures = results.flatMap((result) =>
      result.status === 'fulfilled' ? [result.value] : [],
    )
    if (fixtures.length !== streams.length) {
      const states = await inboxEvidence(users.community, mentionCommand, reply.commandId)
      await test.info().attach('inbox.delivery', {
        contentType: 'application/json',
        body: JSON.stringify({ streams: results.map((result) => result.status), states }),
      })
      for (const result of results) if (result.status === 'rejected') throw result.reason
    }
    await expectUnread(recipient, 1, 1)
    await openAccountMenu(recipient)
    await recipient.getByRole('button', { name: /^(Inbox|收件箱)(?:\s*\d+)?$/ }).click()
    const inbox = recipient.getByRole('region', { name: /^(Inbox|收件箱)$/ })
    for (const [index, stream] of streams.entries()) {
      const [row] = fixtures[index]
      expect(row.read).toBe(false)
      expect(row.readRef).toBeTruthy()
      references.push({ id: row.id, reference: row.readRef! })
      await inbox.getByRole('button', { name: scopes[stream].tab }).click()
      const markButton = inbox.getByRole('button', { name: /^(Mark as read|标为已读)(?:\s|$)/ })
      await markButton.click()
      await expect(inbox.getByText(/^(Read|已读)$/)).toBeVisible()
      expect(await settledEntries(recipient, stream, 1)).toMatchObject([{ id: row.id, read: true }])
      expect(
        (await data<{ mailboxDetail: Row }>(recipient, detail, { id: row.id })).mailboxDetail,
      ).toMatchObject({ id: row.id, read: true })
      await expectUnread(recipient, 0, stream === 'mentions' ? 1 : 0)
    }

    await test.step('Decline direct notices without enrolling in email', async () => {
      await visitSignedIn(recipient, home)
      await openAccountMenu(recipient)
      await recipient.getByRole('button', { name: /^(Inbox|收件箱)(?:\s*\d+)?$/ }).click()
      await recipient.getByRole('button', { name: /^(Notification settings|通知设置)$/ }).click()
      const direct = recipient.getByRole('checkbox', {
        name: /^(Direct mentions and comment replies|直接提及和评论回复)$/,
      })
      await expect(direct).toBeChecked()
      await direct.click()
      const readPreferences = () =>
        data(
          recipient,
          `query InboxChannels {
          directPreferences { enabled generation }
          emailPreferences { verified enabled revision }
        }`,
        )
      await expect.poll(readPreferences).toEqual({
        directPreferences: { enabled: false, generation: 1 },
        emailPreferences: { verified: false, enabled: false, revision: 0 },
      })
      await expect(direct).not.toBeChecked()
      await expectUnread(recipient, 0, 0)
    })

    await recipient.goto(home)
    await openAccountMenu(recipient)
    const logout = recipient.waitForResponse(
      (response) =>
        new URL(response.url()).pathname === '/api/auth/logout' &&
        response.request().method() === 'POST',
    )
    await recipient.getByRole('button', { name: 'Log out', exact: true }).click()
    expect((await logout).ok()).toBe(true)
    await expect.poll(async () => (await session(recipient)).isValid).toBe(false)
    await expect
      .poll(async () =>
        (await recipient.context().cookies(home)).some(
          (cookie) => cookie.name === GROUPHER_AUTH_TOKEN_COOKIE,
        ),
      )
      .toBe(false)
    await assertDenied(recipient, detail, { id: references[0].id })

    await users.signIn(recipient, 'limited', true)
    await visitSignedIn(recipient, home)
    const switched = await session(recipient)
    expect(switched.isValid).toBe(true)
    expect(switched.user?.login).toBe(limitedLogin)
    expect(switched.user?.login).not.toBe(login)
    expect(await settledEntries(recipient, 'mentions', 0)).toEqual([])

    // The Seed run makes limited a member of this community's administrators.
    // The publication freezes that audience, independently of the other account's entries.
    const [publication] = await settledEntries(recipient, 'notifications', 1)
    expect(references.map(({ id }) => id)).not.toContain(publication.id)
    expect(publication).toMatchObject({ read: false })
    expect(publication.readRef).toBeTruthy()
    const publicationDetail = await data<{
      mailboxDetail: {
        id: string
        read: boolean
        title: string
        url: string
        actor: { login: string }
      }
    }>(
      recipient,
      'query InboxPublication($id: ID!) { mailboxDetail(id: $id) { id read title url actor { login } } }',
      { id: publication.id },
    )
    expect(publicationDetail.mailboxDetail).toEqual({
      id: publication.id,
      read: false,
      title,
      url: new URL(href!, sites.community).pathname,
      actor: { login: publisherLogin },
    })
    await expectUnread(recipient, 0, 1)
    for (const { id, reference } of references) {
      await assertDenied(recipient, detail, { id })
      await assertDenied(recipient, mark, { reference })
    }

    await openAccountMenu(recipient)
    await recipient.getByRole('button', { name: /^(Inbox|收件箱)(?:\s*\d+)?$/ }).click()
    await inbox.getByRole('button', { name: scopes.mentions.tab }).click()
    await expect(inbox.getByText(/^(No messages|暂无消息)$/)).toBeVisible()
    await inbox.getByRole('button', { name: scopes.notifications.tab }).click()
    await inbox.getByRole('button', { name: /^(Notification|通知) · / }).click()
    await expect(inbox.getByRole('link', { name: title, exact: true })).toHaveAttribute(
      'href',
      publicationDetail.mailboxDetail.url,
    )
    await inbox.getByRole('button', { name: /^(Mark as read|标为已读)(?:\s|$)/ }).click()
    await expect(inbox.getByText(/^(Read|已读)$/)).toBeVisible()
    expect(await settledEntries(recipient, 'notifications', 1)).toMatchObject([
      { id: publication.id, read: true },
    ])
    await expectUnread(recipient, 0, 0)
  },
)

async function privatePostLink(page: Page, list: URL, title: string) {
  let stage = 'list'
  let status: number | undefined
  const codes = new Set<number>()
  const collectErrors = async (response: Response) => {
    if (new URL(response.url()).pathname !== '/graphql') return
    const payload = await response.json().catch(() => null)
    if (!Array.isArray(payload?.errors)) return
    for (const error of payload.errors) {
      const code = error?.extensions?.code
      if (/^[0-9]{1,6}$/.test(String(code))) codes.add(Number(code))
    }
  }
  page.on('response', collectErrors)
  try {
    status = (await page.goto(list.href))?.status()
    expect(status, 'Private Post list must be accessible to the granted member').toBe(200)
    stage = 'link'
    const href = await page.getByRole('link', { name: title, exact: true }).getAttribute('href')
    expect(href).toMatch(/\/post\/\d+$/)
    return href!
  } catch (error) {
    console.error(
      JSON.stringify({
        stage,
        status: status ?? null,
        graphqlCodes: [...codes],
        pathMatches: new URL(page.url()).pathname === list.pathname,
      }),
    )
    throw error
  } finally {
    page.off('response', collectErrors)
  }
}

async function privateMember({ users, sites }: Parameters<Parameters<typeof test>[2]>[0]) {
  const home = new URL('/home/post', sites.community).href
  const owner = await users.open('owner')
  const recipient = await users.open('member')
  await visitSignedIn(owner, home)
  await visitSignedIn(recipient, home)
  const reader = (await session(recipient)).user
  expect(reader).toBeTruthy()
  const memberIdentity = users.memberIdentity()
  expect(memberIdentity.login).toBe(reader!.login)
  expect(memberIdentity.id, 'Private membership requires a run-owned member ID').toBeDefined()
  expect(String(memberIdentity.id)).toMatch(/^[1-9]\d*$/)
  const community = users.community
  const mutation = `mutation InboxMembership($community: String!, $command: ID!,
      $action: PrivateMembershipAction!, $user: ID!, $member: ID!, $boundary: Int!) {
      updatePrivateMembership(community: $community, commandId: $command, action: $action,
        userId: $user, memberId: $member, boundary: $boundary) { memberId boundary currentBoundary }
    }`
  const change = async (action: 'PRIVATE' | 'GRANT' | 'REVOKE', boundary: number, member = '0') => {
    const variables = {
      community,
      action,
      boundary,
      member,
      command: randomUUID(),
      user: action === 'PRIVATE' ? '0' : String(memberIdentity.id),
    }
    const result = await data<{
      updatePrivateMembership: { memberId: string; boundary: number; currentBoundary: number }
    }>(owner, mutation, variables)
    expect(result.updatePrivateMembership).toMatchObject({
      boundary: boundary + 1,
      currentBoundary: boundary + 1,
    })
    return result.updatePrivateMembership
  }
  const readCommunity =
    'query InboxPrivate($slug: String!) { community(slug: $slug, incViews: false) { slug } }'
  await change('PRIVATE', 0)
  await assertDenied(recipient, readCommunity, { slug: community })
  const member = await change('GRANT', 1)
  expect(member.memberId).not.toBe('0')
  expect(await data(recipient, readCommunity, { slug: community })).toEqual({
    community: { slug: community },
  })

  return { owner, recipient, community, member, change, readCommunity, reader }
}

test(
  'a private member receives one Docker edit mention and loses access on revocation',
  { annotation: { type: 'e2e-key', description: 'community.account.inbox-private-edit' } },
  async ({ users, sites }) => {
    test.setTimeout(240_000)
    const { owner, recipient, community, member, change, readCommunity, reader } =
      await privateMember({ users, sites })

    const { snapshot } = await publishPost(owner, community)
    const topic = await updateDockerTopic(recipient, community)
    const { publishedAt, command } = await publishDockerEdit(
      owner,
      community,
      snapshot,
      reader!.login,
    )
    const deadline = publishedAt + 135_000
    // A minute sweep can dispatch the edit, then the next sweep dispatches the derived topic match.
    const [mention] = await settledEntries(
      recipient,
      'mentions',
      1,
      Math.max(1, deadline - performance.now()),
    )
    await test.info().attach('inbox.private-arrival', {
      contentType: 'application/json',
      body: JSON.stringify({ firstVisibleMs: Math.round(performance.now() - publishedAt) }),
    })
    expect(mention.readRef).toBeTruthy()
    await expectUnread(recipient, 1, 0)
    const merged = await privateEditEvidence(
      community,
      command,
      member.memberId,
      topic.conditionId,
      mention.id,
      deadline,
    )
    expect(merged, 'Original mention and topic Match must share the observed message').toBe(true)
    await test.info().attach('inbox.private-merge', {
      contentType: 'application/json',
      body: JSON.stringify({ merged, verifiedMs: Math.round(performance.now() - publishedAt) }),
    })
    const paused = await updateDockerTopic(recipient, community, topic)
    expect(paused.conditionId).toBe(topic.conditionId)
    expect(await settledEntries(recipient, 'mentions', 1)).toMatchObject([{ id: mention.id }])
    expect(await settledEntries(recipient, 'notifications', 0)).toEqual([])
    await expectUnread(recipient, 1, 0)

    await change('REVOKE', 2, member.memberId)
    await assertDenied(recipient, readCommunity, { slug: community })
    await assertDenied(recipient, detail, { id: mention.id })
    await assertDenied(recipient, mark, { reference: mention.readRef })
    await expectUnread(recipient, 0, 0)
    const renewed = await change('GRANT', 3)
    expect(renewed.memberId).not.toBe(member.memberId)
    expect(await data(recipient, readCommunity, { slug: community })).toEqual({
      community: { slug: community },
    })
    await assertDenied(recipient, detail, { id: mention.id })
    await assertDenied(recipient, mark, { reference: mention.readRef })
    expect(await settledEntries(recipient, 'mentions', 0)).toEqual([])
    expect(await settledEntries(recipient, 'notifications', 0)).toEqual([])
    await expectUnread(recipient, 0, 0)
  },
)

test(
  'a private Post subscriber reads a new comment and loses the old subscription on rejoining',
  { annotation: { type: 'e2e-key', description: 'community.account.inbox-private-post' } },
  async ({ users, sites, page: guest }) => {
    test.setTimeout(240_000)
    const { owner, recipient, community, member, change, readCommunity } = await privateMember({
      users,
      sites,
    })
    const { title, markdown } = await publishPost(owner, community)
    const href = await privatePostLink(
      recipient,
      new URL(`/${community}/post`, sites.community),
      title,
    )
    const url = new URL(href!, sites.community).href
    const article = { community, thread: 'POST' as const, innerId: href!.split('/').pop()! }
    const choice = () =>
      data(
        recipient,
        `query InboxPostChoice($article: ArticlePathInput!) {
        postSubscriptionChoice(article: $article, option: POST_COMMENT) {
          current { subscriptionId paused }
        }
      }`,
        { article: { ...article, innerId: Number(article.innerId) } },
      )
    const controls = recipient
      .getByRole('region', { name: '帖子订阅' })
      .getByText('新评论 · 站内通知', { exact: true })
      .locator('..')
    const subscribe = controls.getByRole('button', { name: '订阅', exact: true })
    const empty = { postSubscriptionChoice: { current: null } }
    const expectPrivateDenial = async (page: Page, response: Response | null) => {
      expect(response?.status()).toBe(404)
      await expect(page.getByRole('heading', { name: 'Not found', exact: true })).toBeVisible()
      await expect(page.getByTestId('article-body')).toHaveCount(0)
      await expect(page.getByRole('region', { name: '帖子订阅' })).toHaveCount(0)
      expect(await response!.text()).not.toContain(markdown)
    }
    expect((await recipient.goto(url))?.status()).toBe(200)
    await expect(recipient.getByTestId('article-body')).toHaveText(markdown)
    await expectPrivateDenial(guest, await guest.goto(url))
    expect(await choice()).toEqual(empty)
    await subscribe.click()
    await expect(controls.getByRole('button', { name: '取消订阅' })).toBeVisible()
    expect(await choice()).toMatchObject({
      postSubscriptionChoice: { current: { subscriptionId: expect.any(String), paused: false } },
    })
    expect(await settledEntries(recipient, 'mentions', 0)).toEqual([])
    expect(await settledEntries(recipient, 'notifications', 0)).toEqual([])

    const comment = await publish(owner, {
      action: 'comment.create',
      commandId: randomUUID(),
      target: { article },
      payload: { content: { format: 'markdown', markdown: 'A new top-level comment' } },
    })
    expect(String(comment.comment.innerId)).toMatch(/^[1-9]\d*$/)
    const [row] = await settledEntries(recipient, 'notifications', 1, 135_000)
    expect(row.read).toBe(false)
    expect(row.readRef).toBeTruthy()
    expect(await settledEntries(recipient, 'mentions', 0)).toEqual([])
    await expectUnread(recipient, 0, 1)
    await openAccountMenu(recipient)
    await recipient.getByRole('button', { name: /^(Inbox|收件箱)(?:\s*\d+)?$/ }).click()
    const inbox = recipient.getByRole('region', { name: /^(Inbox|收件箱)$/ })
    await inbox.getByRole('button', { name: scopes.notifications.tab }).click()
    await inbox.getByRole('button', { name: /^(Mark as read|标为已读)(?:\s|$)/ }).click()
    await expect(inbox.getByText(/^(Read|已读)$/)).toBeVisible()
    expect(await settledEntries(recipient, 'notifications', 1)).toMatchObject([
      { id: row.id, read: true },
    ])
    await expectUnread(recipient, 0, 0)

    await change('REVOKE', 2, member.memberId)
    await assertDenied(recipient, readCommunity, { slug: community })
    await assertDenied(recipient, detail, { id: row.id })
    await expectPrivateDenial(recipient, await recipient.reload())
    const renewed = await change('GRANT', 3)
    expect(renewed.memberId).not.toBe(member.memberId)
    expect((await recipient.goto(url))?.status()).toBe(200)
    await expect(recipient.getByTestId('article-body')).toHaveText(markdown)
    await expect(subscribe).toBeVisible()
    expect(await choice()).toEqual(empty)
    await assertDenied(recipient, detail, { id: row.id })
    await assertDenied(recipient, mark, { reference: row.readRef })
    expect(await settledEntries(recipient, 'mentions', 0)).toEqual([])
    expect(await settledEntries(recipient, 'notifications', 0)).toEqual([])
    await expectUnread(recipient, 0, 0)
  },
)
