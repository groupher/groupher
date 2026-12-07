/** Rechecks active feedback views every ten seconds, with shorter backoff while the worker catches up. */
export const feedbackRefreshMs = (pending: boolean, reads: number): number =>
  pending ? Math.min(1_000 * 2 ** Math.min(reads, 2), 4_000) : 10_000

/** Selects existing Ticket queries that can expose feedback from a Post in this community. */
export const isTicketFeedbackQuery = (key: readonly unknown[], community: string): boolean => {
  if (key[0] !== 'ticket') return false
  switch (key[1]) {
    case 'kanban':
    case 'page':
      return key[3] === community
    case 'detail':
    case 'internal-detail':
    case 'internal-page':
    case 'feedback':
      return key[2] === community
    default:
      return false
  }
}
