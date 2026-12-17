export const LOG_SEARCH_KEYS = [
  'login',
  'level',
  'ticketId',
  'component',
  'httpRequestId',
  'operationRef',
  'jobId',
  'after',
  'before',
  'selectedAfter',
  'selectedBefore',
  'cursor',
] as const

export type TLogSearch = Partial<
  Record<(typeof LOG_SEARCH_KEYS)[number] | 'eventId' | 'eventDay', string>
>

export type TLogProps = {
  search: TLogSearch
  onSearch: (patch: Partial<TLogSearch>) => void
  onCommunity: (slug: string) => void
}
