import type {
  TicketTimelinePageQuery,
  TimelineDependencyFieldsFragment,
} from '~/graphql/generated/graphql'

export type TTimelineRow = TicketTimelinePageQuery['ticketTimeline']['entries'][number]
export type TDependency = TimelineDependencyFieldsFragment
export const DAY = 86400000
export const DAYS = 28
export const CELL = 32
export const WIDTH = DAYS * CELL
export const ROW = 48

/** UTC Monday containing the supplied instant. */
export function weekStart(time: number) {
  const midnight = Math.floor(time / DAY) * DAY
  return midnight - ((new Date(midnight).getUTCDay() + 6) % 7) * DAY
}

/** Day-sized bars include the end date and clip to the visible window. */
export function barBounds(row: TTimelineRow, start: number) {
  const day = (value: string) => Math.floor((Date.parse(value) - start) / DAY)
  const left = Math.max(0, day(row.plannedStartAt!)) * CELL
  const right = Math.min(DAYS, day(row.plannedEndAt!) + 1) * CELL
  return { left, right }
}

/** Identity of a directed edge across independently paged rows. */
export function dependencyKey(edge: TDependency) {
  return [
    edge.predecessorId,
    edge.predecessorEndpoint,
    edge.successorId,
    edge.successorEndpoint,
  ].join(':')
}

/** Route from the actual source side to the specified destination side between rows. */
export function edgePath(
  x1: number,
  y1: number,
  startSide: boolean,
  x2: number,
  y2: number,
  endSide: boolean,
) {
  const a = x1 + (startSide ? -8 : 8)
  const b = x2 + (endSide ? -8 : 8)
  const middle = y2 + (y1 < y2 ? -ROW / 2 : ROW / 2)
  return `M${x1},${y1} H${a} V${middle} H${b} V${y2} H${x2}`
}
