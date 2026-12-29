import { randomUUID } from 'node:crypto'

import type { Page } from '@playwright/test'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
} from '../../../../packages/contracts/src/auth'
import { openAccountMenu } from '../../fixtures/account-menu'
import { privateMember } from '../../fixtures/private-member'
import { publishPost } from '../../fixtures/publisher'
import { expect, test } from '../../fixtures/users'

test.skip(
  process.env.CI !== 'true' || process.env.SCENARIO_INBOX !== '1',
  'Requires the isolated subscription environment',
)

type Variables = Record<string, unknown>
type Result<T> = { data?: T; errors?: { path?: string[]; extensions?: { code?: number } }[] }
type TicketVersion = { id: string; lifecycleVersion: number; workflowVersion: number }
type Row = { id: string; read: boolean; readRef: string }

async function request<T>(page: Page, query: string, variables: Variables) {
  return page.evaluate(
    async ({ query, variables, csrf, value }) => {
      const response = await fetch('/graphql', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', [csrf]: value },
        body: JSON.stringify({ query, variables }),
      })
      return { status: response.status, body: (await response.json()) as Result<T> }
    },
    { query, variables, csrf: GROUPHER_AUTH_CSRF_HEADER, value: GROUPHER_AUTH_CSRF_VALUE },
  )
}

async function data<T>(page: Page, query: string, variables: Variables = {}) {
  const { status, body } = await request<T>(page, query, variables)
  expect(status).toBe(200)
  expect(
    body.errors?.map(({ path, extensions }) => ({ path, code: extensions?.code })) ?? [],
  ).toEqual([])
  expect(body.data).toBeTruthy()
  return body.data!
}

async function denied(page: Page, query: string, variables: Variables) {
  const { status, body } = await request(page, query, variables)
  expect(status === 401 || status === 403 || Boolean(body.errors?.length)).toBe(true)
  expect(Object.values(body.data ?? {}).every((value) => value === null)).toBe(true)
}

const detail = 'query TicketNotice($id: ID!) { mailboxDetail(id: $id) { id title url read } }'
const mark =
  'mutation TicketRead($reference: String!) { markRead(reference: $reference) { state } }'
const ticketRead = `query TicketPublic($community: String!, $innerId: Int!) {
  ticket(community: $community, innerId: $innerId) {
    title digest plainText activity { entries { __typename } }
    updates { visibility body }
  }
}`

async function inbox(page: Page, count: number, timeout = 25_000) {
  let rows: Row[] = []
  await expect
    .poll(
      async () => {
        const result = await data<{
          pagedNotifications: { pending: boolean; continuation: string | null; entries: Row[] }
          pagedMentions: { pending: boolean; continuation: string | null; entries: Row[] }
        }>(
          page,
          `query TicketStreams($pagi: PagiInput!) {
      pagedNotifications(pagi: $pagi) { pending continuation entries { id read readRef } }
      pagedMentions(pagi: $pagi) { pending continuation entries { id } }
    }`,
          { pagi: { cursor: { first: 20 } } },
        )
        rows = result.pagedNotifications.entries
        return {
          ready: [result.pagedNotifications, result.pagedMentions].every(
            (stream) => !stream.pending && !stream.continuation,
          ),
          notifications: rows.length,
          mentions: result.pagedMentions.entries.length,
        }
      },
      { timeout, intervals: [500, 1000, 2000, 5000] },
    )
    .toEqual({ ready: true, notifications: count, mentions: 0 })
  return rows
}

async function publishTicket(owner: Page, community: string, postId: string, title: string) {
  const created = await data<{
    createTicketFromPost: TicketVersion & {
      workingCopyRevision: number
      publicationPreview: string
    }
  }>(
    owner,
    `mutation CreateTicket($community: String!, $post: ID!, $title: String!, $command: ID!) {
    createTicketFromPost(community: $community, postId: $post, title: $title,
      digest: "Private project progress", commandId: $command) {
      id lifecycleVersion workflowVersion workingCopyRevision publicationPreview
    }
  }`,
    { community, post: postId, title, command: randomUUID() },
  )
  const draft = created.createTicketFromPost
  expect(draft.publicationPreview).toBeTruthy()
  const published = await data<{ publishTicket: TicketVersion & { innerId: number } }>(
    owner,
    `mutation PublishTicket($community: String!, $id: ID!, $command: ID!, $preview: String!,
      $revision: Int!, $lifecycle: Int!, $workflow: Int!) {
      publishTicket(community: $community, id: $id, commandId: $command, reason: "Reviewed",
        expectedPreview: $preview, revision: $revision, expectedLifecycleVersion: $lifecycle,
        expectedWorkflowVersion: $workflow) { id innerId lifecycleVersion workflowVersion }
    }`,
    {
      community,
      id: draft.id,
      command: randomUUID(),
      preview: draft.publicationPreview,
      revision: draft.workingCopyRevision,
      lifecycle: draft.lifecycleVersion,
      workflow: draft.workflowVersion,
    },
  )
  expect(published.publishTicket.innerId).toBeGreaterThan(0)
  return published.publishTicket
}

async function progress(
  owner: Page,
  community: string,
  ticket: TicketVersion,
  visibility: 'PUBLIC' | 'INTERNAL',
  body: string,
) {
  const result = await data<{ addTicketUpdate: TicketVersion }>(
    owner,
    `mutation TicketProgress($community: String!, $id: ID!, $command: ID!, $body: String!,
      $visibility: TicketUpdateVisibilityEnum!, $lifecycle: Int!, $workflow: Int!) {
      addTicketUpdate(community: $community, id: $id, commandId: $command, body: $body,
        visibility: $visibility, expectedLifecycleVersion: $lifecycle,
        expectedWorkflowVersion: $workflow) { id lifecycleVersion workflowVersion }
    }`,
    {
      community,
      id: ticket.id,
      command: randomUUID(),
      body,
      visibility,
      lifecycle: ticket.lifecycleVersion,
      workflow: ticket.workflowVersion,
    },
  )
  return result.addTicketUpdate
}

test(
  'private Ticket progress reaches a subscribed member once and revocation closes the old subscription',
  { annotation: { type: 'e2e-key', description: 'community.account.inbox-private-ticket' } },
  async ({ users, sites, page: guest }) => {
    test.setTimeout(240_000)
    const {
      owner,
      recipient: reader,
      community,
      member,
      change,
    } = await privateMember({ users, sites })
    const { snapshot } = await publishPost(owner, community)
    const title = `Private Ticket ${community}`
    const ticket = await publishTicket(owner, community, snapshot.articleId, title)
    const path = { community, innerId: ticket.innerId }
    const url = new URL(`/${community}/ticket/${ticket.innerId}`, sites.community).href
    const choice = () =>
      data(
        reader,
        `query TicketChoice($community: String!, $innerId: Int!) {
        ticketSubscriptionChoice(community: $community, innerId: $innerId) {
          current { subscriptionId paused emailEnabled }
        }
      }`,
        path,
      )
    const controls = reader.getByRole('region', { name: '工单订阅' })
    const subscribe = controls.getByRole('button', { name: '订阅', exact: true })
    const empty = { ticketSubscriptionChoice: { current: null } }
    const internal = `Internal ${randomUUID()}`
    const published = `Progress ${randomUUID()}`

    expect((await reader.goto(url))?.status()).toBe(200)
    await expect(reader.getByRole('heading', { name: title, exact: true })).toBeVisible()
    await expect(controls.getByText('工单进展 · 站内通知', { exact: true })).toBeVisible()
    expect(await choice()).toEqual(empty)
    await subscribe.click()
    await expect(controls.getByRole('button', { name: '取消订阅' })).toBeVisible()
    expect(await choice()).toMatchObject({
      ticketSubscriptionChoice: {
        current: { subscriptionId: expect.any(String), paused: false, emailEnabled: false },
      },
    })
    await inbox(reader, 0)

    const updated = await progress(owner, community, ticket, 'INTERNAL', internal)
    await inbox(reader, 0)
    await progress(owner, community, updated, 'PUBLIC', published)
    const [row] = await inbox(reader, 1, 135_000)
    expect(row.read).toBe(false)
    expect(row.readRef).toBeTruthy()
    const message = await data<{ mailboxDetail: { title: string; url: string } }>(reader, detail, {
      id: row.id,
    })
    expect(message.mailboxDetail.title).toBe(title)
    expect(new URL(message.mailboxDetail.url, sites.community).pathname).toBe(new URL(url).pathname)
    const memberPage = await reader.reload()
    expect(memberPage?.status()).toBe(200)
    expect(await memberPage!.text()).not.toContain(internal)
    await expect(reader.getByText(published, { exact: true })).toBeVisible()
    await expect(reader.getByText(internal, { exact: true })).toHaveCount(0)
    const visible = await data<{ ticket: { activity: null; updates: object[] } }>(
      reader,
      ticketRead,
      path,
    )
    expect(visible.ticket.activity).toBeNull()
    expect(visible.ticket.updates).toEqual([{ visibility: 'PUBLIC', body: published }])

    const anonymous = await guest.goto(url)
    expect(anonymous?.status()).toBe(404)
    const html = await anonymous!.text()
    for (const secret of [title, published, internal]) expect(html).not.toContain(secret)
    await expect(guest.getByRole('region', { name: '工单订阅' })).toHaveCount(0)
    await denied(guest, ticketRead, path)

    await openAccountMenu(reader)
    await reader.getByRole('button', { name: /^(Inbox|收件箱)(?:\s*\d+)?$/ }).click()
    const mailbox = reader.getByRole('region', { name: /^(Inbox|收件箱)$/ })
    await mailbox.getByRole('button', { name: /^(Notifications|通知)(?:\s*\d+)?$/ }).click()
    await mailbox.getByRole('button', { name: /^(Mark as read|标为已读)(?:\s|$)/ }).click()
    await expect(mailbox.getByText(/^(Read|已读)$/)).toBeVisible()
    expect(await inbox(reader, 1)).toMatchObject([{ id: row.id, read: true }])

    await change('REVOKE', 2, member.memberId)
    const revoked = await reader.reload()
    expect(revoked?.status()).toBe(404)
    const revokedHtml = await revoked!.text()
    for (const secret of [title, published, internal]) expect(revokedHtml).not.toContain(secret)
    await expect(controls).toHaveCount(0)
    await denied(reader, ticketRead, path)
    await denied(reader, detail, { id: row.id })
    await denied(reader, mark, { reference: row.readRef })
    await inbox(reader, 0)
    expect((await change('GRANT', 3)).memberId).not.toBe(member.memberId)
    expect((await reader.goto(url))?.status()).toBe(200)
    await expect(reader.getByRole('heading', { name: title, exact: true })).toBeVisible()
    await expect(subscribe).toBeVisible()
    expect(await choice()).toEqual(empty)
    await denied(reader, detail, { id: row.id })
    await denied(reader, mark, { reference: row.readRef })
    await inbox(reader, 0)
  },
)
