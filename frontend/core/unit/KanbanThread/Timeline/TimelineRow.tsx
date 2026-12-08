import useTrans from '~/hooks/useTrans'
import CommunityPreviewLink from '~/ui/CommunityPreviewLink'

import { barBounds, DAY, DAYS, WIDTH, ROW, type TTimelineRow, type TDependency } from './geometry'
import useSalon from './salon'

export default function TimelineRow({
  row,
  community,
  today,
  incoming,
  start,
  selected,
  onSelect,
}: {
  community: string
  row: TTimelineRow
  today: number
  incoming: TDependency[]
  start: number
  selected: boolean
  onSelect: () => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const { left, right } = barBounds(row, start)
  const todayOffset = Math.floor(today / DAY) - start / DAY
  const blocked = (endpoint: 'START' | 'FINISH') =>
    incoming.some((e) => e.waiting && e.successorEndpoint === endpoint)
  const label = [
    row.title,
    blocked('START') && t('ticket.board.wait_start'),
    blocked('FINISH') && t('ticket.board.wait_finish'),
  ]
    .filter(Boolean)
    .join(' · ')
  return (
    <div className={s.row} style={{ height: ROW }}>
      <CommunityPreviewLink
        className={s.label}
        href={`/${community}/ticket/${row.id}`}
        previewId={row.id}
        title={label}
      >
        #{row.id} {row.title}
      </CommunityPreviewLink>
      <div className={s.lane} style={{ width: WIDTH }}>
        {[0, 1, 2, 3].map((i) => (
          <span key={i} className={s.grid} style={{ left: (i * WIDTH) / 4 }} />
        ))}
        {todayOffset >= 0 && todayOffset < DAYS && (
          <span aria-hidden className={s.today} style={{ left: (todayOffset * WIDTH) / DAYS }} />
        )}
        <button
          type='button'
          className={s.bar(selected)}
          style={{ left, width: right - left }}
          aria-label={label}
          aria-pressed={selected}
          onClick={onSelect}
          title={label}
        >
          {row.title}
          {(['START', 'FINISH'] as const).map(
            (endpoint) =>
              blocked(endpoint) && (
                <span
                  key={endpoint}
                  aria-hidden
                  className={s.stripe(endpoint === 'FINISH')}
                  style={{
                    backgroundImage:
                      'repeating-linear-gradient(135deg, transparent 0 2px, currentColor 2px 3px)',
                  }}
                />
              ),
          )}
        </button>
      </div>
    </div>
  )
}
