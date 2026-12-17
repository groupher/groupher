export type TFindingSort = 'RECENT' | 'OCCURRENCES' | 'RATIO'

export type TFindingsSearch = {
  view?: 'findings' | 'events' | 'mcp' | 'api'
  findingId?: string
  findingSort?: TFindingSort
  findingComponent?: 'command' | 'ticket_projection'
  findingHistory?: boolean
  findingCursor?: string
  findingDay?: string
  findingFrom?: string
  findingUntil?: string
  evidenceCursor?: string
  evidenceLogin?: string
  evidenceTicket?: string
}

export type TFindingsProps = {
  search: TFindingsSearch
  onSearch: (patch: Partial<TFindingsSearch>) => void
}
