import { QueryClient } from '@tanstack/react-query'
import { describe, expect, it } from 'vitest'

import { viewerQueryKeys } from './key'
import { ticketQueryKeys } from './ticket'

const owner = 'user:owner'
const member = 'user:member'

describe('Workspace protected query cache ownership', () => {
  it('keeps ReviewBot and pending review results in their requesting account', () => {
    const client = new QueryClient()
    client.setQueryData(viewerQueryKeys.reviewBotConfig(owner, 'home', 'ARTICLE'), {
      reviewPrompt: 'private',
    })
    client.setQueryData(viewerQueryKeys.reviewQueue(owner, 'home', 1), [{ id: 'private' }])
    expect(
      client.getQueryData(viewerQueryKeys.reviewBotConfig(member, 'home', 'ARTICLE')),
    ).toBeUndefined()
    expect(client.getQueryData(viewerQueryKeys.reviewQueue(member, 'home', 1))).toBeUndefined()
  })

  it('does not share internal Ticket detail or board data after switching accounts', () => {
    const client = new QueryClient()
    client.setQueryData(ticketQueryKeys.internalDetail('home', 'ticket', owner), {
      internal: 'private',
    })
    client.setQueryData(ticketQueryKeys.kanban('home', 'internal', 20, {}, owner), {
      private: true,
    })
    expect(
      client.getQueryData(ticketQueryKeys.internalDetail('home', 'ticket', member)),
    ).toBeUndefined()
    expect(
      client.getQueryData(ticketQueryKeys.kanban('home', 'internal', 20, {}, member)),
    ).toBeUndefined()
    expect(ticketQueryKeys.kanban('home', 'public', 20, {}, owner)).toEqual(
      ticketQueryKeys.kanban('home', 'public', 20, {}, member),
    )
  })
})
