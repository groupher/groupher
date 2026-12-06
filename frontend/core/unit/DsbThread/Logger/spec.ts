export type TLogSearch = {
  login?: string
  level?: string
  ticketId?: string
  component?: string
  httpRequestId?: string
  operationRef?: string
  jobId?: string
  after?: string
  before?: string
  selectedAfter?: string
  selectedBefore?: string
  cursor?: string
}
export type TLogProps = {
  search: TLogSearch
  onSearch: (patch: Partial<TLogSearch>) => void
  onCommunity: (slug: string) => void
}
