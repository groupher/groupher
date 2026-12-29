import type { QueryClient } from '@tanstack/react-query'

/** Withdraws internal Ticket data before another account can render the same Dash route. */
export const resetTicketSession = (client: QueryClient): Promise<void> =>
  client.resetQueries({
    predicate: ({ queryKey }) => {
      if (queryKey[0] !== 'ticket') return false
      switch (queryKey[1]) {
        case 'kanban':
        case 'page':
        case 'search':
          return queryKey[2] === 'internal'
        case 'detail':
        case 'internal-detail':
        case 'internal-page':
        case 'post-links-internal':
        case 'assignee-candidates':
        case 'dependencies':
        case 'dependency-search':
        case 'tag-groups':
        case 'timeline':
          return true
        default:
          return false
      }
    },
  })
