import { loadKanban } from '@dash/server/cms'
import { QueryClient } from '@tanstack/react-query'
import { expect, it, vi } from 'vitest'

import { DEFAULT_EFFECTIVE_PAGI_CONFIG } from '~/lib/pagination/params'

import { dashQueries } from './queries'

vi.mock('@dash/server/cms', () => ({
  loadKanban: vi.fn(),
  loadPagedChangelogs: vi.fn(),
  loadPagedPosts: vi.fn(),
  loadTicketInternal: vi.fn(),
}))

it('passes configured page size and revision to the private Kanban SSR loader', async () => {
  vi.mocked(loadKanban).mockResolvedValue(null)

  await new QueryClient().fetchQuery(
    dashQueries.kanban('home', {
      ...DEFAULT_EFFECTIVE_PAGI_CONFIG,
      defaultSize: 17,
      revision: 7,
    }),
  )

  expect(loadKanban).toHaveBeenCalledWith({
    data: { community: 'home', pagi: { offset: { page: 1, size: 17, configRevision: 7 } } },
  })
})
