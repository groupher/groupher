import { queryOptions } from '@tanstack/react-query'
import {
  loadKanban,
  loadPagedChangelogs,
  loadPagedPosts,
  loadTicketInternal,
} from '@workspace/server/cms'

import { DEFAULT_EFFECTIVE_PAGI_CONFIG, firstOffsetPagi } from '~/lib/pagination/params'
import { articleQueryKeys, ticketQueryKeys } from '~/query'
import { feedbackRefreshMs } from '~/query/ticketFeedbackRefresh'

export const workspaceQueries = {
  ticketInternal: (community: string, id: string, accountScope: string | null) =>
    queryOptions({
      queryKey: ticketQueryKeys.internalDetail(community, id, accountScope),
      queryFn: ({ signal }) =>
        loadTicketInternal({ data: { community, id, accountScope }, signal }),
      staleTime: 0,
      refetchInterval: ({ state }) =>
        feedbackRefreshMs(
          state.data?.feedbackSummary.participation.state === 'PENDING',
          state.dataUpdateCount,
        ),
    }),
  posts: (community: string, config = DEFAULT_EFFECTIVE_PAGI_CONFIG) =>
    queryOptions({
      queryKey: articleQueryKeys.pagiPosts(
        { community, page: 1, size: config.defaultSize },
        { ...config, api: 'offset', mode: 'PAGE' },
      ),
      queryFn: () =>
        loadPagedPosts({
          data: {
            community,
            pagi: {
              offset: { page: 1, size: config.defaultSize, configRevision: config.revision },
            },
          },
        }),
      staleTime: 60_000,
    }),
  changelogs: (community: string, config = DEFAULT_EFFECTIVE_PAGI_CONFIG) =>
    queryOptions({
      queryKey: articleQueryKeys.pagiChangelogs(
        { community, page: 1, size: config.defaultSize },
        { ...config, api: 'offset', mode: 'PAGE' },
      ),
      queryFn: () =>
        loadPagedChangelogs({
          data: {
            community,
            pagi: {
              offset: { page: 1, size: config.defaultSize, configRevision: config.revision },
            },
          },
        }),
      staleTime: 60_000,
    }),
  kanban: (
    community: string,
    config = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    accountScope: string | null,
  ) =>
    queryOptions({
      queryKey: ticketQueryKeys.kanban(community, 'internal', config.defaultSize, {}, accountScope),
      queryFn: () =>
        loadKanban({
          data: {
            community,
            accountScope,
            pagi: firstOffsetPagi(config),
          },
        }),
      staleTime: 0,
    }),
}
