import { useQuery, useQueries } from '@tanstack/react-query'
import { useState } from 'react'

import TYPE from '~/const/type'
import type { TicketCardFieldsFragment } from '~/graphql/generated/graphql'
import usePagiConfig from '~/hooks/usePagiConfig'
import { toPagiGraphQLInput } from '~/lib/pagination/params'
import { Q } from '~/query'
import { isInternalTicketPageDenied } from '~/query/ticket'
import type {
  TGraphQLPagiPageInfo,
  TPagiRequest,
  TPaginationMode,
  TResState,
  TTicketFilter,
  TTicketStatus,
  TTicketViewModel,
} from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import useDsb from '~/stores/dsb/hooks'

const boards = ['todo', 'wip', 'done'] as const
type Board = (typeof boards)[number]
type TKanbanPageData = {
  entries: readonly TicketCardFieldsFragment[]
  pageInfo: TGraphQLPagiPageInfo
}

export type TKanbanPage = {
  entries: readonly TTicketViewModel[]
  pageInfo?: TGraphQLPagiPageInfo
  mode: TPaginationMode
  setPage: (page: number) => void
  next: () => void
  retry: () => void
  pending: boolean
  error: unknown
}

type TRes = Record<Board, TKanbanPage> & { resState: TResState }

/** Reads the dedicated public or internal Ticket board with server-computed source totals. */
export default function useKanbanTickets(internal = false, filter: TTicketFilter = {}): TRes {
  const { accountScope } = useAccount()
  const { slug } = useCommunity()
  const { config, ready } = usePagiConfig(useDsb(), slug)
  const initialPagi = toPagiGraphQLInput({
    api: 'offset',
    page: 1,
    size: config.defaultSize,
    configRevision: config.revision,
  })
  const query = useQuery({
    ...Q.ticket.kanban(slug, initialPagi, internal, filter, accountScope),
    enabled: ready && !!slug && (!internal || !!accountScope),
  })
  const scope = `${slug}:${config.revision}:${internal ? accountScope : 'public'}:${JSON.stringify(filter)}`
  const [positions, setPositions] = useState<{
    scope: string
    requests: Partial<Record<Board, TPagiRequest[]>>
  }>({ scope, requests: {} })
  const requests = positions.scope === scope ? positions.requests : {}
  const setPosition = (board: Board, request: TPagiRequest) =>
    setPositions((current) => {
      const existing = current.scope === scope ? current.requests : {}
      const prior = existing[board] || []
      if (
        config.mode !== 'PAGE' &&
        request.api === 'offset' &&
        prior.some((item) => item.api === 'offset' && item.page === request.page)
      )
        return current
      return {
        scope,
        requests: {
          ...existing,
          [board]: config.mode === 'PAGE' ? [request] : [...prior, request],
        },
      }
    })
  const pageRequests = boards.flatMap((board) =>
    (requests[board] || []).map((request) => ({ board, request })),
  )
  const pages = useQueries({
    queries: pageRequests.map(({ board, request }) =>
      Q.ticket.page(
        slug,
        board.toUpperCase() as TTicketStatus,
        toPagiGraphQLInput(request),
        internal,
        filter,
        accountScope,
      ),
    ),
  })

  const retryForTicket = new Map<string, () => void>()
  const boardPages: Partial<Record<Board, TKanbanPageData>> = {}
  for (const board of boards) {
    const indices = pageRequests.flatMap((item, index) => (item.board === board ? [index] : []))
    const lastIndex = indices.at(-1)
    if (lastIndex !== undefined && isInternalTicketPageDenied(pages[lastIndex].error)) continue
    const head = query.isError ? undefined : query.data?.[board]
    for (const ticket of head?.entries ?? []) retryForTicket.set(ticket.id, query.refetch)
    for (const index of indices) {
      for (const ticket of pages[index].data?.entries ?? [])
        retryForTicket.set(ticket.id, pages[index].refetch)
    }
    const loaded = indices.flatMap((index) =>
      !pages[index].isError && pages[index].data ? [pages[index].data!] : [],
    )
    const selectedPages = requests[board]?.length
      ? config.mode === 'PAGE'
        ? loaded.slice(-1)
        : [...(head ? [head] : []), ...loaded]
      : head
        ? [head]
        : []
    const seen = new Set<string>()
    const entries = selectedPages
      .flatMap((page) => page.entries)
      .filter((ticket) => {
        if (seen.has(ticket.id)) return false
        seen.add(ticket.id)
        return true
      })
    const last = selectedPages.at(-1)
    if (last) {
      boardPages[board] = { ...last, entries }
    }
  }

  const toViewModels = (board: Board): TKanbanPage => {
    const page = boardPages[board]
    const index = pageRequests.map((item) => item.board).lastIndexOf(board)
    const active = index < 0 ? undefined : pages[index]
    const entries = (page?.entries || []).map((ticket) => ({
      content: ticket,
      stats: ticket.feedbackSummary,
      retryFeedback: retryForTicket.get(ticket.id) ?? query.refetch,
    }))

    return {
      pageInfo: page?.pageInfo,
      entries,
      setPage: (selectedPage) =>
        setPosition(board, {
          api: 'offset',
          page: selectedPage,
          size: config.defaultSize,
          configRevision: config.revision,
        }),
      next: () => {
        const info = page?.pageInfo
        if (info?.__typename === 'OffsetPageInfo' && info.hasNextPage)
          setPosition(board, {
            api: 'offset',
            page: info.page + 1,
            size: info.size,
            configRevision: config.revision,
          })
      },
      retry: () => void (active ? active.refetch() : query.refetch()),
      mode: config.mode,
      pending: active ? active.isFetching : query.isFetching,
      error: active ? active.error : query.error,
    }
  }

  return {
    resState: (!query.data && query.isFetching
      ? TYPE.RES_STATE.LOADING
      : TYPE.RES_STATE.DONE) as TResState,
    todo: toViewModels('todo'),
    wip: toViewModels('wip'),
    done: toViewModels('done'),
  }
}
