import { randomUUID } from 'node:crypto'

import { visitSignedIn } from './account-menu'
import { assertDenied, data, session } from './member-graphql'
import { observe } from './observation'
import { expect, type test } from './users'

export async function privateMember({ users, sites }: Parameters<Parameters<typeof test>[2]>[0]) {
  const home = new URL('/home/post', sites.community).href
  const owner = await users.open('owner')
  const recipient = await users.open('member')
  // 两个独立上下文的导航互不依赖，权限变更仍在两者完成后按原顺序执行。
  await observe('fixture.identity-navigation', async () => {
    const results = await Promise.allSettled([
      observe('fixture.owner-navigation', () => visitSignedIn(owner, home)),
      observe('fixture.member-navigation', () => visitSignedIn(recipient, home)),
    ])
    const failures = results.flatMap((result) =>
      result.status === 'rejected' ? [result.reason] : [],
    )
    if (failures.length) throw new AggregateError(failures, 'Private identity navigation failed')
  })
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
    const result = await observe(`membership.${action.toLowerCase()}`, () =>
      data<{
        updatePrivateMembership: { memberId: string; boundary: number; currentBoundary: number }
      }>(owner, mutation, variables),
    )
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
