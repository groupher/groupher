import { JSDOM } from 'jsdom'

import { isolatedReads } from '../../../fixtures/isolated-reads'
import { expect, test } from '../../../fixtures/users'
import { voteRoundtrip } from '../../../fixtures/vote-roundtrip'
import { visit, refresh, visitSignedIn, preparePostList, publishPost } from '../../browser-phase'

test.use({ siteApps: ['community'] })

test(
  'a guest and a member open a Post in a new community without a homepage',
  { annotation: { type: 'e2e-key', description: 'community.post.no-homepage' } },
  async ({ users, sites, page: guest }) => {
    const owner = await users.open('owner')
    const member = await users.open('member')
    const base = `${sites.community}/${users.community}`
    await visit(owner, `${base}/about`)
    const { title, markdown } = await publishPost(owner, users.community)

    const response = await visit(guest, `${base}/post`)
    expect(response?.status()).toBe(200)
    const { document }: { document: Document } = new JSDOM(await response!.text()).window
    const sidebar = document.querySelector('[data-test-id="thread-sidebar"]')
    expect(sidebar).toBeTruthy()
    expect(sidebar!.querySelector('[data-testid="community-homepage"]')).toBeNull()
    expect(
      Array.from(document.querySelectorAll('a'), (link) => link.textContent?.trim()),
    ).toContain(title)
    await guest.getByRole('link', { name: title, exact: true }).click()
    await expect(guest.getByTestId('article-body')).toHaveText(markdown)

    await visitSignedIn(member, `${base}/about`)
    await member.locator(`a[href="/${users.community}/post"]:visible`).first().click()
    await member.getByRole('link', { name: title, exact: true }).click()
    await expect(member.getByTestId('article-body')).toHaveText(markdown)
  },
)

test(
  'a member votes on a fresh Post detail and withdraws the vote after reloading',
  {
    annotation: [
      { type: 'e2e-key', description: 'community.post.detail.vote-roundtrip' },
      { type: 'scenario-step', description: 'post.upvote' },
      { type: 'scenario-step', description: 'post.undo-upvote' },
    ],
  },
  async ({ users, sites, page: guest }) => {
    const owner = await users.open('owner')
    const member = await users.open('member')
    await preparePostList(owner, sites.community, users.community)
    const { title, markdown } = await publishPost(owner, users.community)
    await refresh(owner)
    const href = await owner.getByRole('link', { name: title, exact: true }).getAttribute('href')
    expect(href).toMatch(/\/post\/\d+$/)
    const detail = new URL(href!, sites.community).href

    await isolatedReads(visitSignedIn(member, detail), visit(guest, detail))
    const vote = member.getByTestId('upvote').getByRole('button', { name: /^\d+$/ })
    const publicVote = guest.getByTestId('upvote').getByRole('button', { name: /^\d+$/ })
    await voteRoundtrip({
      member,
      guest,
      memberVote: vote,
      guestVote: publicVote,
      entry: 'detail',
      revisit: () => visitSignedIn(member, detail),
      verifyContent: () => expect(member.getByTestId('article-body')).toHaveText(markdown),
    })
  },
)
