import { GATE_ACTION } from '@groupher/contracts/gate'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useGate from '~/hooks/useGate'
import { communityLogStats, pagedCommunityLogs } from '~/schemas/pages/logger'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import { localDay, observerPeriods } from '~/unit/ObserverGroups/periods'

import { isCompleteLogId, isValidLogJobId, isValidLogTime, isValidLogText } from './filters'
import type { TLogProps, TLogSearch } from './spec'

/** Shares authorized URL filters between daily counts and paged community logs. */
export default function useLogic({ search, onSearch }: TLogProps) {
  const queryClient = useQueryClient()
  const { slug, ref } = useCommunity()
  const { accountScope } = useAccount()
  const gate = useGate({ community: { slug, ref: ref ?? '' } })
  const allowed = gate.can(GATE_ACTION.LOGGER_READ, { scope: 'community', community: slug })
  const userAllowed = gate.can(GATE_ACTION.LOGGER_USER_READ, {
    scope: 'community',
    community: slug,
  })
  const { login = '', level = '', ticketId = '', cursor } = search
  const [initialTime] = useState(() => new Date().toISOString())
  const [today] = useState(localDay)
  const before = search.before && isValidLogTime(search.before) ? search.before : initialTime
  const after =
    search.after && isValidLogTime(search.after)
      ? search.after
      : new Date(new Date(before).getTime() - 30 * 86_400_000).toISOString()
  const window = { after, before }
  const selection =
    search.selectedAfter &&
    search.selectedBefore &&
    isValidLogTime(search.selectedAfter) &&
    isValidLogTime(search.selectedBefore)
      ? { after: search.selectedAfter, before: search.selectedBefore }
      : undefined
  const dimensions = {
    ...(search.jobId && isValidLogJobId(search.jobId) ? { jobId: Number(search.jobId) } : {}),
    ...(userAllowed && login ? { login } : {}),
    ...(search.component ? { component: search.component } : {}),
    ...(search.httpRequestId ? { httpRequestId: search.httpRequestId } : {}),
    ...(search.eventId ? { eventId: search.eventId } : {}),
    ...(search.operationRef ? { operationRef: search.operationRef } : {}),
    ...(level ? { level } : {}),
    ...(ticketId ? { ticketId } : {}),
  }
  const statsFilter = { ...dimensions, ...window }
  const listWindow = selection
    ? {
        after: new Date(
          Math.max(Date.parse(window.after), Date.parse(selection.after)),
        ).toISOString(),
        before: new Date(
          Math.min(Date.parse(window.before), Date.parse(selection.before)),
        ).toISOString(),
      }
    : window
  const periods = observerPeriods(search.eventDay ?? today)
  const filter = { ...dimensions, ...listWindow }
  const groupedFilter = { ...filter, periods }
  const validIds =
    isCompleteLogId(ticketId) &&
    isCompleteLogId(search.operationRef ?? '') &&
    isCompleteLogId(search.eventId ?? '')
  const invalidFilter =
    !validIds ||
    !isValidLogText(login) ||
    !isValidLogText(search.httpRequestId ?? '') ||
    !isValidLogJobId(search.jobId ?? '') ||
    [search.after, search.before, search.selectedAfter, search.selectedBefore].some(
      (value) => value != null && !isValidLogTime(value),
    ) ||
    Date.parse(after) >= Date.parse(before) ||
    Date.parse(before) - Date.parse(after) > 31 * 86_400_000
  const canRead = !!accountScope && allowed && (!login || userAllowed) && !invalidFilter
  const listEnabled = canRead && Date.parse(filter.after) < Date.parse(filter.before)
  const stats = useQuery({
    queryKey: ['community-logger', accountScope, slug, 'stats', statsFilter],
    queryFn: () => {
      if (!accountScope) throw new Error('Account context required for log reads')
      return browserGraphQLRequest(
        communityLogStats,
        { community: slug, filter: statsFilter },
        { accountScope },
      )
    },
    enabled: canRead,
  })
  const list = useQuery({
    queryKey: ['community-logger', accountScope, slug, 'list', groupedFilter, cursor],
    queryFn: () => {
      if (!accountScope) throw new Error('Account context required for log reads')
      return browserGraphQLRequest(
        pagedCommunityLogs,
        { community: slug, filter: groupedFilter, cursor },
        { accountScope },
      )
    },
    enabled: listEnabled,
  })
  const update = (patch: Partial<TLogSearch>) =>
    onSearch({ after, before, ...patch, cursor: undefined })

  return {
    slug,
    gate,
    allowed,
    userAllowed,
    invalidFilter,
    emptySelection: canRead && !listEnabled,
    login,
    level,
    ticketId,
    selection,
    periods,
    window,
    stats,
    list,
    filter,
    setLogin: (value: string) => update({ login: value }),
    setLevel: (value: string) => update({ level: value }),
    setTicketId: (value: string) => update({ ticketId: value }),
    setSelection: (value: typeof selection) =>
      update({ selectedAfter: value?.after, selectedBefore: value?.before }),
    setWindow: (value: typeof window) =>
      update({ ...value, selectedAfter: undefined, selectedBefore: undefined }),
    update,
    refresh: () => {
      const now = new Date()
      const duration = Date.parse(before) - Date.parse(after)
      const boundedDuration =
        Number.isFinite(duration) && duration > 0
          ? Math.min(duration, 31 * 86_400_000)
          : 30 * 86_400_000
      const nextWindow = {
        before: now.toISOString(),
        after: new Date(now.getTime() - boundedDuration).toISOString(),
      }
      const nextAfter = selection
        ? Math.max(Date.parse(nextWindow.after), Date.parse(selection.after))
        : Date.parse(nextWindow.after)
      const nextBefore = selection
        ? Math.min(Date.parse(nextWindow.before), Date.parse(selection.before))
        : Date.parse(nextWindow.before)
      const sameListWindow =
        nextAfter === Date.parse(filter.after) && nextBefore === Date.parse(filter.before)
      if (cursor && listEnabled && sameListWindow) {
        void queryClient
          .fetchQuery({
            queryKey: ['community-logger', accountScope, slug, 'list', groupedFilter, undefined],
            queryFn: () => {
              if (!accountScope) throw new Error('Account context required for log reads')
              return browserGraphQLRequest(
                pagedCommunityLogs,
                { community: slug, filter: groupedFilter, cursor: undefined },
                { accountScope },
              )
            },
            staleTime: 0,
          })
          .catch(() => {
            // 目标查询保存错误状态，由列表的重试入口处理。
          })
      }
      update({ ...nextWindow, eventDay: localDay(now) })
      if (!cursor && listEnabled && sameListWindow) void list.refetch()
    },
    setCursor: (value: string | undefined) =>
      onSearch({
        after,
        before,
        eventDay: search.eventDay ?? today,
        cursor: value,
      }),
  }
}
