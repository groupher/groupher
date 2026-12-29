'use client'

import * as Icon from '@groupher/icons/site'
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

import { browserGraphQLRequest } from '~/graphql/client'
import useGate from '~/hooks/useGate'
import { granted } from '~/hooks/useGate/facts'
import { defaultWorkspacePath } from '~/hooks/useGate/workspace-access'
import usePagiPosition from '~/hooks/usePagiPosition'
import {
  SELECT_COL_ID,
  type TSortDir,
  useMultiSelection,
  useScrollStuck,
  useStickyColumns,
} from '~/hooks/useTanTable'
import useTrans from '~/hooks/useTrans'
import type { CommunityFieldsFragment } from '~/lib/graphql/generated/graphql'
import { Link } from '~/platform'
import { viewerQueryKeys } from '~/query/key'
import {
  administeredCommunities,
  pagedCommunities as pagedCommunitiesDocument,
} from '~/schemas/pages/community'
import { currentCommunityGateFacts, currentGlobalPassport } from '~/schemas/pages/passport'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import TableLoading from '~/ui/Loading/Table'
import Pagi from '~/ui/Pagi'

import { workspaceCommunityRootHref } from '../../SideMenu/navigation'
import useConfirmedWorkspaceLocation from '../../SideMenu/useConfirmedWorkspaceLocation'
import FilterBar from '../FilterBar'
import useSalon, { cn } from './salon'

const SORTABLE_COLUMN = ['subscribersCount', 'views', 'articlesCount']
const CLASSIC_ALIGN_LEFT = ['name', 'desc']
const CLASSIC_ALIGN_RIGHT = ['timestamps']

export default function Communities() {
  const { accountScope } = useAccount()
  const { searchStr } = useConfirmedWorkspaceLocation()
  const { slug, ref } = useCommunity()
  const { isRoot } = useGate({ community: { slug, ref: ref ?? '' } })
  const position = usePagiPosition(accountScope ?? '')
  const query = useQuery({
    queryKey: [
      ...viewerQueryKeys.all,
      accountScope,
      'workspace-communities',
      isRoot,
      position.input,
    ],
    queryFn: async ({ signal }) => {
      const options = { signal, accountScope: accountScope ?? undefined }
      if (isRoot) {
        return (
          await browserGraphQLRequest(
            pagedCommunitiesDocument,
            { pagi: position.input, userHasLogin: false },
            options,
          )
        ).pagedCommunities
      }
      const [result, passport] = await Promise.all([
        browserGraphQLRequest(administeredCommunities, { pagi: position.input }, options),
        browserGraphQLRequest(currentGlobalPassport, {}, options),
      ])
      const page = result.administeredCommunities
      if (!page) return null
      const global = passport.currentGlobalPassport
      const admitted = await Promise.all(
        (page.entries ?? []).map(async (entry) => {
          if (!entry?.slug || !entry.ref) return null
          const { currentCommunityAdmin: membership } = await browserGraphQLRequest(
            currentCommunityGateFacts,
            { communityRef: entry.ref },
            options,
          )
          const gate = {
            isRoot: global?.isRoot === true,
            isLord: membership?.isLord === true,
            can: (
              action: Parameters<typeof granted>[2],
              context: Parameters<typeof granted>[3] = {},
            ) => granted(global, membership, action, context),
          }
          return defaultWorkspacePath(entry.slug, gate) ? entry : null
        }),
      )
      return { ...page, entries: admitted.filter((entry) => entry !== null) }
    },
    enabled: !!accountScope,
  })
  const pagedCommunities = query.data
  const loading = !pagedCommunities && query.isFetching
  const s = useSalon({ loading: false })
  const { t } = useTrans()

  const [sorting, setSorting] = useState<SortingState>([])
  const [showSelectColumn, setShowSelectColumn] = useState(false)
  const { scrollRef, stuck } = useScrollStuck()

  // useMount(loadCommunities)

  const data = (pagedCommunities?.entries ?? []).filter(
    (entry): entry is NonNullable<typeof entry> => entry != null,
  )
  const { metaRef, selectColumn, selectedCount, clear } = useMultiSelection()

  const columns = useMemo<ColumnDef<CommunityFieldsFragment, unknown>[]>(() => {
    return [
      selectColumn(),

      {
        id: 'name',
        header: () => <div className={s.title}>{t('dsb.cms.communities.name')}</div>,
        cell: ({ row }) => (
          <Link navigation='router' href={workspaceCommunityRootHref(row.original.slug, searchStr)}>
            {row.original.title}
          </Link>
        ),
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
        cell: ({ row }) => (
          <div className='text-center'>
            {row.original.pending ? t('dsb.cms.communities.pending.todo') : '–'}
          </div>
        ),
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
        cell: ({ row }) => (
          <div className='text-right'>{row.original.insertedAt?.slice(0, 10)}</div>
        ),
        size: 120,
      },
    ]
  }, [selectColumn, s.title, s.cell, searchStr, t])

  const table = useLegacyTable({
    data,
    columns,
    state: { sorting },
    onSortingChange: setSorting,
    getCoreRowModel: getCoreRowModel(),
    getSortedRowModel: getSortedRowModel(),
    getRowId: (row, index) => `${row.slug}:${index ?? 0}`,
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
                        {sortDir === 'asc' && <Icon.ArrowLeft className={s.icon.arrowUp} />}
                        {sortDir === 'desc' && <Icon.ArrowLeft className={s.icon.arrowDown} />}
                        {!sortDir && <Icon.Funnel className={s.icon.filter} />}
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
