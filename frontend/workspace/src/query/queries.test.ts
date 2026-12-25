import { QueryClient } from '@tanstack/react-query'
import { loadKanban } from '@workspace/server/cms'
import { expect, it, vi } from 'vitest'

import { DEFAULT_EFFECTIVE_PAGI_CONFIG } from '~/lib/pagination/params'

import { workspaceQueries } from './queries'

vi.mock('@workspace/server/cms', () => ({
  loadKanban: vi.fn(),
  loadPagedChangelogs: vi.fn(),
  loadPagedPosts: vi.fn(),
  loadTicketInternal: vi.fn(),
}))

it('passes configured page size and revision to the private Kanban SSR loader', async () => {
  vi.mocked(loadKanban).mockResolvedValue(null)

  await new QueryClient().fetchQuery(
    workspaceQueries.kanban(
      'home',
      {
        ...DEFAULT_EFFECTIVE_PAGI_CONFIG,
        defaultSize: 17,
        revision: 7,
      },
      'user:owner',
    ),
  )

  expect(loadKanban).toHaveBeenCalledWith({
    data: {
      community: 'home',
      accountScope: 'user:owner',
      pagi: { offset: { page: 1, size: 17, configRevision: 7 } },
    },
  })
})
