import { useState } from 'react'

import useTrans from '~/hooks/useTrans'

import type { TWorkspaceNode } from '../../Editor/SideTree/spec'
import useSalon from './salon/drawer'

type Props = {
  nodes: TWorkspaceNode[]
  queuedNodeIds: string[]
  blocked: boolean
  onEnqueue: (nodeIds: string[]) => void
}

export default function NavigationSelection({ nodes, queuedNodeIds, blocked, onEnqueue }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const [selected, setSelected] = useState<string[]>([])
  const queued = new Set(queuedNodeIds)
  const titles = new Map(nodes.map((node) => [node.nodeId, node.title]))
  const candidates = nodes.filter(
    (node) =>
      (node.type === 'PIN' || node.type === 'LINK') && !node.published && !queued.has(node.nodeId),
  )
  const nodeIds = candidates
    .filter((node) => selected.includes(node.nodeId))
    .map((node) => node.nodeId)
  if (!candidates.length) return null

  return (
    <div className={s.menu}>
      <p>{t('dsb.doc.queue.navigation_hint')}</p>
      {candidates.map((node) => (
        <label key={node.nodeId} className='flex items-start gap-2 break-all'>
          <input
            type='checkbox'
            checked={selected.includes(node.nodeId)}
            disabled={blocked}
            onChange={(event) =>
              setSelected(
                event.currentTarget.checked
                  ? [...selected, node.nodeId]
                  : selected.filter((id) => id !== node.nodeId),
              )
            }
          />
          <span>
            {node.type === 'PIN' ? t('dsb.doc.queue.pin') : t('dsb.doc.queue.link')}
            {' · '}
            {titles.get(node.parentNodeId ?? '')} / {node.title}
            {node.href && <span className='block'>{node.href}</span>}
          </span>
        </label>
      ))}
      <button
        type='button'
        className={s.publishButton}
        disabled={blocked || !nodeIds.length}
        onClick={() => onEnqueue(nodeIds)}
      >
        {t('dsb.doc.queue.enqueue_navigation')}
      </button>
    </div>
  )
}
