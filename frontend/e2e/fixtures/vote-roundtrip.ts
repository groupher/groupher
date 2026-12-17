import { expect, test, type Locator, type Page, type Request } from '@playwright/test'

const actions = [
  { id: 'post.upvote', operation: 'UpvotePost', pressed: 'true', count: '1' },
  { id: 'post.undo-upvote', operation: 'UndoUpvotePost', pressed: 'false', count: '0' },
] as const

export async function voteRoundtrip(input: {
  member: Page
  guest: Page
  memberVote: Locator
  guestVote: Locator
  entry: 'list' | 'detail'
  revisit: () => Promise<void>
  verifyContent?: () => Promise<void>
}) {
  const { member, guest, memberVote, guestVote, entry, revisit, verifyContent } = input
  await expect(memberVote).toHaveAttribute('aria-pressed', 'false')
  await expect(guestVote).toHaveText('0')

  for (const { id, operation, pressed, count } of actions) {
    await test.step(id, async () => {
      let polls = 0
      let pollOutcome = 'not-run'
      const operations: string[] = []
      const record = (request: Request) => {
        if (request.method() !== 'POST') return
        try {
          const body = request.postDataJSON()
          const name = body?.operationName ?? body?.query?.match(/\bmutation\s+(\w+)/)?.[1]
          if (name === 'UpvotePost' || name === 'UndoUpvotePost') operations.push(name)
        } catch {
          // Other POST formats carry no GraphQL operation.
        }
      }
      member.on('request', record)
      try {
        await memberVote.click()
        await expect(memberVote).toHaveText(count)
        await verifyContent?.()
        await revisit()
        await expect(memberVote).toHaveText(count)
        await expect(memberVote).toHaveAttribute('aria-pressed', pressed)

        pollOutcome = 'timeout'
        await expect(async () => {
          polls += 1
          await guest.reload()
          await expect(guestVote).toHaveText(count, { timeout: 1500 })
        }).toPass({ timeout: 20000 })
        pollOutcome = 'passed'
        expect(operations).toEqual([operation])
      } finally {
        member.off('request', record)
        await test.info().attach(id, {
          contentType: 'application/json',
          body: JSON.stringify({ entry, operations, polls, pollOutcome }),
        })
      }
    })
  }
}
