/* *
 * KanbanThread
 *
 */

import GtdDoneSVG from '@groupher/icons/site/TaskDone'
import GtdWipSVG from '@groupher/icons/site/TaskInProgress'
import GtdTodoSVG from '@groupher/icons/site/TaskTodo'
import type { ReactNode, RefObject, UIEvent } from 'react'

import { KANBAN_BOARD } from '~/const/thread'
import useKanbanTickets, { type TKanbanPage } from '~/hooks/useKanbanTickets'
import useLayout from '~/hooks/useLayout'
import useNameAlias from '~/hooks/useNameAlias'
import useTrans from '~/hooks/useTrans'
import type { TKanbanBoard, TTicketFilter } from '~/spec'

import KanbanItem from '../KanbanItem'
import EmptyItem from '../KanbanItem/EmptyItem'
import PageControls from '../PageControls'
import useSalon from './salon/columns'

type TColumn = {
  key: string
  count: number
  icon: ReactNode
  title: string
  bodyClassName: string
  posts: TKanbanPage
  internal: boolean
}

function HeaderColumn({ column, className = '' }: { column: TColumn; className?: string }) {
  const s = useSalon()

  return (
    <div className={className}>
      <div className={s.header}>
        {column.icon}
        <h4 className={s.label}>{column.title}</h4>
        <div className={s.subTitle}>{column.count}</div>
        <div className='grow' />
      </div>
    </div>
  )
}

function BodyColumn({ column, className = '' }: { column: TColumn; className?: string }) {
  const s = useSalon()
  const hasEntries = column.posts.entries.length > 0

  return (
    <div className={`${s.columnBase} ${className}`.trim()}>
      <div className={column.bodyClassName}>
        {!hasEntries && !column.posts.error && !column.posts.pending && <EmptyItem />}
        {hasEntries &&
          column.posts.entries.map((item) => (
            <KanbanItem key={item.content.id} viewModel={item} internal={column.internal} />
          ))}
        <PageControls page={column.posts} />
      </div>
    </div>
  )
}

/** Exposes columns data state and actions through the shared React hook boundary. */
export function useColumnsData(internal = false, ticketFilter: TTicketFilter = {}) {
  const s = useSalon()
  const { t } = useTrans()
  const kanbanAlias = useNameAlias('kanban')
  const { kanbanBoards } = useLayout()

  const { todo, wip, done } = useKanbanTickets(internal, ticketFilter)

  const resolveTitle = (key: string, fallback: string) => kanbanAlias[key]?.name || fallback

  const columnMap: Record<TKanbanBoard, TColumn> = {
    [KANBAN_BOARD.TODO]: {
      key: 'todo',
      title: resolveTitle('todo', t('article.status.todo')),
      count:
        (todo.pageInfo?.__typename === 'OffsetPageInfo'
          ? todo.pageInfo.totalCount
          : todo.entries.length) ?? 0,
      icon: <GtdTodoSVG className={s.todoIcon} />,
      bodyClassName: s.todoBody,
      posts: todo,
      internal,
    },
    [KANBAN_BOARD.WIP]: {
      key: 'wip',
      title: resolveTitle('wip', t('article.status.wip')),
      count:
        (wip.pageInfo?.__typename === 'OffsetPageInfo'
          ? wip.pageInfo.totalCount
          : wip.entries.length) ?? 0,
      icon: <GtdWipSVG className={s.wipIcon} />,
      bodyClassName: s.wipBody,
      posts: wip,
      internal,
    },
    [KANBAN_BOARD.DONE]: {
      key: 'done',
      title: resolveTitle('done', t('article.status.done')),
      count:
        (done.pageInfo?.__typename === 'OffsetPageInfo'
          ? done.pageInfo.totalCount
          : done.entries.length) ?? 0,
      icon: <GtdDoneSVG className={s.doneIcon} />,
      bodyClassName: s.doneBody,
      posts: done,
      internal,
    },
  }

  return kanbanBoards.flatMap((board) => columnMap[board] || [])
}

export function HeaderRow({
  columns,
  trackRef,
  className = '',
}: {
  columns: TColumn[]
  trackRef?: RefObject<HTMLDivElement | null>
  className?: string
}) {
  const s = useSalon(columns.length)

  return (
    <div className={`${s.headerRowViewport} ${className}`.trim()}>
      <div ref={trackRef} className={s.columnsTrack}>
        {columns.map((column) => (
          <HeaderColumn key={column.key} column={column} className={s.scrollColumn} />
        ))}
      </div>
    </div>
  )
}

export function BodyRow({
  columns,
  scrollRef,
  onScroll,
}: {
  columns: TColumn[]
  scrollRef: RefObject<HTMLDivElement | null>
  onScroll: (event: UIEvent<HTMLDivElement>) => void
}) {
  const s = useSalon(columns.length)

  return (
    <div ref={scrollRef} className={s.scroller} onScroll={onScroll}>
      <div className={s.columnsTrack}>
        {columns.map((column) => (
          <BodyColumn key={column.key} column={column} className={s.scrollColumn} />
        ))}
      </div>
    </div>
  )
}
