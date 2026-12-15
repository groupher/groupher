'use client'

import ArrowSVG from '@groupher/icons/site/ArrowLeft'
import FilterSVG from '@groupher/icons/site/Funnel'
import { useQuery } from '@tanstack/react-query'
import { flexRender, type SortingState } from '@tanstack/react-table'
import {
  getCoreRowModel,
  getSortedRowModel,
  type LegacyColumnDef as ColumnDef,
  useLegacyTable,
} from '@tanstack/react-table/legacy'
import { includes } from 'ramda'
import { startTransition, useMemo, useState } from 'react'

import usePagiPosition from '~/hooks/usePagiPosition'
import {
  SELECT_COL_ID,
  type TSortDir,
  useMultiSelection,
  useScrollStuck,
  useStickyColumns,
} from '~/hooks/useTanTable'
import useTrans from '~/hooks/useTrans'
import type { PagedCommunitiesQuery } from '~/lib/graphql/generated/graphql'
import { graphqlQueryOptions } from '~/query'
import { pagedCommunities as pagedCommunitiesDocument } from '~/schemas/pages/community'
import type { TCommunity } from '~/spec'
import TableLoading from '~/ui/Loading/Table'
import Pagi from '~/ui/Pagi'

import FilterBar from '../FilterBar'
import useSalon, { cn } from './salon'

const SORTABLE_COLUMN = ['subscribersCount', 'views', 'articlesCount']
const CLASSIC_ALIGN_LEFT = ['name', 'desc']
const CLASSIC_ALIGN_RIGHT = ['timestamps']

export default function Communities() {
  const position = usePagiPosition('communities')
  const query = useQuery(
    graphqlQueryOptions<PagedCommunitiesQuery>(pagedCommunitiesDocument, {
      pagi: position.input,
      userHasLogin: false,
    }),
  )
  const pagedCommunities = query.data?.pagedCommunities
  const loading = !pagedCommunities && query.isFetching
  const s = useSalon({ loading: false })
  const { t } = useTrans()

  const [sorting, setSorting] = useState<SortingState>([])
  const [showSelectColumn, setShowSelectColumn] = useState(false)
  const { scrollRef, stuck } = useScrollStuck()

  // useMount(loadCommunities)

  const data = (pagedCommunities?.entries ?? []) as TCommunity[]
  const { metaRef, selectColumn, selectedCount, clear } = useMultiSelection()

  const columns = useMemo<ColumnDef<TCommunity, unknown>[]>(() => {
    return [
      selectColumn(),

      {
        id: 'name',
        header: () => <div className={s.title}>{t('dsb.cms.communities.name')}</div>,
        cell: () => <div>{t('dsb.cms.communities.cell.todo')}</div>,
        size: 180,
        meta: { sticky: 'left' },
      },

      {
        accessorKey: 'desc',
        id: 'desc',
        header: () => <div className={s.title}>{t('dsb.cms.communities.desc')}</div>,
        cell: ({ getValue }) => (
          <div className={cn(s.cell, 'truncate')}>{String(getValue() ?? '')}</div>
        ),
        size: 200,
      },

      {
        id: 'status',
        header: () => (
          <div className={cn(s.title, 'text-center')}>{t('dsb.cms.communities.status')}</div>
        ),
        cell: () => <div className='text-center'>{t('dsb.cms.communities.pending.todo')}</div>,
        size: 90,
      },

      {
        accessorKey: 'subscribersCount',
        id: 'subscribersCount',
        header: () => (
          <div className={cn(s.title, 'text-center')}>{t('dsb.cms.communities.followers')}</div>
        ),
        cell: ({ getValue }) => (
          <div className={cn(s.cell, 'text-center')}>{Number(getValue() ?? 0)}</div>
        ),
        size: 80,
        enableSorting: true,
      },

      {
        accessorKey: 'views',
        id: 'views',
        header: () => (
          <div className={cn(s.title, 'text-center')}>{t('dsb.cms.communities.views')}</div>
        ),
        cell: ({ getValue }) => (
          <div className={cn(s.cell, 'text-center')}>{Number(getValue() ?? 0)}</div>
        ),
        size: 80,
        enableSorting: true,
      },

      {
        accessorKey: 'articlesCount',
        id: 'articlesCount',
        header: () => (
          <div className={cn(s.title, 'text-center')}>{t('dsb.cms.communities.content')}</div>
        ),
        cell: ({ getValue }) => (
          <div className={cn(s.cell, 'text-center')}>{Number(getValue() ?? 0)}</div>
        ),
        size: 80,
        enableSorting: true,
      },

      {
        id: 'timestamps',
        header: () => (
          <div className={cn(s.title, 'text-right')}>{t('dsb.cms.communities.timestamps')}</div>
        ),
        cell: () => <div className='text-right'>{t('dsb.cms.communities.timestamp.todo')}</div>,
        size: 120,
      },
    ]
  }, [selectColumn, s.title, s.cell])

  const table = useLegacyTable({
    data,
    columns,
    state: { sorting },
    onSortingChange: setSorting,
    getCoreRowModel: getCoreRowModel(),
    getSortedRowModel: getSortedRowModel(),
    getRowId: (row, index) => row.id ?? `${row.slug}:${index ?? 0}`,
    meta: metaRef,
  })

  const sticky = useStickyColumns(table, { showSelectColumn })
  const rows = table.getRowModel().rows

  return (
    <>
      <FilterBar
        checkboxActive={showSelectColumn}
        triggerCheckbox={(next) => {
          startTransition(() => {
            setShowSelectColumn(next)
            clear()
          })
        }}
        selectedCount={selectedCount}
      />

      <div
        ref={scrollRef}
        data-select={showSelectColumn ? 'on' : 'off'}
        data-stuck-left={stuck.left ? 'on' : 'off'}
        data-stuck-right={stuck.right ? 'on' : 'off'}
        className={s.table.wrapper}
      >
        <div className={s.table.inner}>
          {/* header */}
          <div className={cn('flex border-b', s.table.border)}>
            {table.getHeaderGroups().map((hg) =>
              hg.headers.map((header) => {
                const col = header.column
                const canSort = col.getCanSort()
                const sortDir = col.getIsSorted() as TSortDir
                const showSortIcon = includes(col.id, SORTABLE_COLUMN)

                const p = sticky.header(col.id)
                const isSelectCol = col.id === SELECT_COL_ID

                return (
                  <button
                    key={header.id}
                    type='button'
                    className={cn(
                      s.table.actionBtn,
                      CLASSIC_ALIGN_LEFT.includes(col.id) && '!justify-start',
                      CLASSIC_ALIGN_RIGHT.includes(col.id) && '!justify-end',
                      canSort && s.table.canSort,
                      isSelectCol && 'table-col-select',
                      p.className,
                    )}
                    style={p.style}
                    onClick={canSort ? col.getToggleSortingHandler() : undefined}
                  >
                    {isSelectCol ? (
                      <div className='table-col-select-inner'>
                        {flexRender(header.column.columnDef.header, header.getContext())}
                      </div>
                    ) : (
                      <span className='truncate'>
                        {flexRender(header.column.columnDef.header, header.getContext())}
                      </span>
                    )}

                    {!isSelectCol && showSortIcon && (
                      <>
                        {sortDir === 'asc' && <ArrowSVG className={s.icon.arrowUp} />}
                        {sortDir === 'desc' && <ArrowSVG className={s.icon.arrowDown} />}
                        {!sortDir && <FilterSVG className={s.icon.filter} />}
                      </>
                    )}
                  </button>
                )
              }),
            )}
          </div>

          {/* body */}
          <div>
            {rows.map((row) => (
              <div key={row.id} className={cn('border-b', s.table.border)}>
                <div className='flex'>
                  {row.getVisibleCells().map((cell) => {
                    const colId = cell.column.id
                    const p = sticky.cell(colId)
                    const isSelectCol = colId === SELECT_COL_ID

                    return (
                      <div
                        key={cell.id}
                        className={cn(s.table.cell, isSelectCol && 'table-col-select', p.className)}
                        style={p.style}
                      >
                        {isSelectCol ? (
                          <div className='table-col-select-inner'>
                            {flexRender(cell.column.columnDef.cell, cell.getContext())}
                          </div>
                        ) : (
                          flexRender(cell.column.columnDef.cell, cell.getContext())
                        )}
                      </div>
                    )
                  })}
                </div>
              </div>
            ))}
          </div>
        </div>

        {loading && <TableLoading className='absolute top-10' />}
      </div>
      <Pagi pageInfo={pagedCommunities?.pageInfo} onChange={position.setPage} />
    </>
  )
}
