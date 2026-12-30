import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'

import SourceManager from './SourceManager'

const request = vi.hoisted(() => vi.fn())
vi.mock('./schema', () => ({
  default: { sources: 'list', checkSource: 'check', disconnectSource: 'disconnect' },
}))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:alice' }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/unit/DsbThread/SideMenu/useWorkspaceEditGuard', () => ({ default: vi.fn() }))
vi.mock('./salon/job_targets', () => ({ default: () => ({}) }))

const source = {
  connectionId: 'source',
  version: 'v1',
  platform: 'github',
  repo: 'acme/docs',
  actions: ['check_updates', 'adjust_mappings', 'disconnect'],
  mappings: [],
  status: 'active',
}
const button = (key: string) =>
  screen.findByRole('button', { name: 'dsb.doc.bulk_import.job.' + key })

function mount(client = new QueryClient()) {
  const onJobChange = vi.fn()
  render(
    <QueryClientProvider client={client}>
      <SourceManager onJobChange={onJobChange} />
    </QueryClientProvider>,
  )
  return onJobChange
}

afterEach(() => sessionStorage.clear())

it('checks updates using the authoritative connection version and opens the new job', async () => {
  request
    .mockResolvedValueOnce({ docImportSources: [source] })
    .mockResolvedValueOnce({ checkDocImportSource: { jobId: 'next' } })
    .mockResolvedValueOnce({ docImportSources: [source] })
  const open = mount()
  fireEvent.click(await button('adjustMappings'))
  await waitFor(() => expect(open).toHaveBeenCalledWith('next'))
  expect(request).toHaveBeenCalledWith(
    'check',
    {
      community: 'home',
      connectionId: 'source',
      version: 'v1',
      commandId: expect.any(String),
    },
    { accountScope: 'user:alice' },
  )
})

it('requires explicit disconnection and hides unavailable actions for archives', async () => {
  const archive = { ...source, platform: 'archive', actions: ['disconnect'] }
  request
    .mockResolvedValueOnce({ docImportSources: [archive] })
    .mockResolvedValueOnce({ disconnectDocImportSource: { connectionId: 'source' } })
    .mockResolvedValueOnce({ docImportSources: [{ ...archive, status: 'disabled', actions: [] }] })
  mount()
  fireEvent.click(await button('disconnect'))
  expect(request).toHaveBeenCalledTimes(1)
  expect(screen.queryByText('dsb.doc.bulk_import.job.checkUpdates')).toBeNull()
  fireEvent.click(await button('disconnectConfirm'))
  expect(await screen.findByText('dsb.doc.bulk_import.job.disconnected')).toBeInTheDocument()
  expect(request).toHaveBeenCalledWith(
    'disconnect',
    expect.objectContaining({
      connectionId: 'source',
      version: 'v1',
      commandId: expect.any(String),
    }),
    expect.any(Object),
  )
})

it('clears only the denied source scope and hides cached mappings', async () => {
  const client = new QueryClient()
  const key = ['docs-import-sources', 'user:alice', 'home']
  const other = ['docs-import-sources', 'user:other', 'home']
  client.setQueryData(key, [source])
  client.setQueryData(other, [source])
  request.mockRejectedValueOnce(new Error('forbidden'))
  mount(client)
  expect(await screen.findByRole('alert')).toBeInTheDocument()
  expect(screen.queryByText(/acme\/docs/)).toBeNull()
  expect(client.getQueryData(key)).toEqual([])
  expect(client.getQueryData(other)).toEqual([source])
})
