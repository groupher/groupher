import { useId } from 'react'

import {
  barBounds,
  dependencyKey,
  edgePath,
  ROW,
  WIDTH,
  type TTimelineRow,
  type TDependency,
} from './geometry'
import useSalon from './salon'

export default function DependencyLines({
  rows,
  edges,
  start,
  selected,
}: {
  rows: TTimelineRow[]
  edges: TDependency[]
  start: number
  selected: string | null
}) {
  const marker = useId()
  const s = useSalon()
  const positions = new Map(
    rows.map((row, i) => [row.id, { ...barBounds(row, start), y: ROW * (i + 0.5) }]),
  )
  return (
    <svg
      aria-hidden
      className={s.wires}
      style={{ left: '13rem' }}
      width={WIDTH}
      height={rows.length * ROW}
    >
      <defs>
        <marker id={marker} markerWidth='5' markerHeight='5' refX='4' refY='2.5' orient='auto'>
          <path d='M0 0 L5 2.5 L0 5' fill='currentColor' />
        </marker>
      </defs>
      {edges.map((edge) => {
        const a = positions.get(edge.predecessorId),
          b = positions.get(edge.successorId)
        if (!a || !b) return null
        const p = edge.predecessorEndpoint === 'START',
          q = edge.successorEndpoint === 'START'
        const active = selected === edge.predecessorId || selected === edge.successorId
        return (
          <path
            key={dependencyKey(edge)}
            d={edgePath(p ? a.left : a.right, a.y, p, q ? b.left : b.right, b.y, q)}
            fill='none'
            stroke='currentColor'
            opacity={active ? 1 : selected ? 0.16 : 0.45}
            strokeWidth={active ? 2 : 1}
            style={{ markerEnd: `url(#${marker})` }}
          />
        )
      })}
    </svg>
  )
}
