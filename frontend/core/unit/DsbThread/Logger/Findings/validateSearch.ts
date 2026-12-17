import { validDay } from '~/unit/ObserverGroups/periods'

import { isCompleteLogId, isValidLogText } from '../filters'
import type { TFindingsSearch } from './spec'

/** 仅将受支持的发现筛选和公开标识保存到 Dash 路由。 */
export default function validateFindingsSearch(input: Record<string, unknown>): TFindingsSearch {
  const { view, findingSort, findingComponent, findingHistory } = input
  const result: TFindingsSearch = {}
  if (view === 'events' || view === 'findings' || view === 'mcp' || view === 'api')
    result.view = view
  if (findingSort === 'RECENT' || findingSort === 'OCCURRENCES' || findingSort === 'RATIO')
    result.findingSort = findingSort
  if (findingComponent === 'command' || findingComponent === 'ticket_projection')
    result.findingComponent = findingComponent
  if (findingHistory === true) result.findingHistory = true
  for (const field of ['findingId', 'evidenceTicket'] as const) {
    const value = input[field]
    if (typeof value === 'string' && value && isCompleteLogId(value)) result[field] = value
  }
  for (const field of ['findingCursor', 'evidenceCursor', 'evidenceLogin'] as const) {
    const value = input[field]
    if (typeof value === 'string' && value && isValidLogText(value)) result[field] = value
  }
  for (const field of ['findingDay', 'findingFrom', 'findingUntil'] as const) {
    const day = validDay(input[field])
    if (day) result[field] = day
  }
  return result
}
