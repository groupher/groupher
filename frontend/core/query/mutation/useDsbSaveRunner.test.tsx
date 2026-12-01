import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import type { DocumentNode } from 'graphql'
import type { ReactNode } from 'react'

import { dsbKeys } from '~/query'
import type { TDsb, TDsbFieldMap } from '~/spec'
import { createDsbShellStore } from '~/stores/dsbShell'
import { readDemoFields } from '~/stores/dsbShell/demoFields'
import type { TDsbEditableFields } from '~/stores/dsbShell/spec'

import useDsbSaveRunner from './useDsbSaveRunner'
import type { TDsbSaveExecution } from './useDsbSaveRunner'

const mocks = vi.hoisted(() => ({
  executeCommand: vi.fn(),
  runCmdIntent: vi.fn(),
  toast: vi.fn(),
}))

vi.mock('~/query/mutation/optimistic/execute', () => ({ executeCommand: mocks.executeCommand }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:test' }) }))
vi.mock('~/query/mutation/cmdIntent', () => ({ runCmdIntent: mocks.runCmdIntent }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (value: string) => value }) }))
vi.mock('~/ui/Toaster', () => ({ toast: mocks.toast }))

const DUMMY_SCHEMA = {} as DocumentNode

describe('useDsbSaveRunner', () => {
  beforeEach(() => {
    window.localStorage.clear()
    mocks.executeCommand.mockReset()
    mocks.runCmdIntent.mockReset()
    mocks.runCmdIntent.mockImplementation(async () => ({ confirmed: true }))
  })

  it('reconciles the editor store without seeding the shared Dsb Query cache', async () => {
    const queryClient = new QueryClient({
      defaultOptions: { mutations: { retry: false }, queries: { retry: false } },
    })
    queryClient.setQueryData(dsbKeys.slug('first'), { title: 'first baseline' } as TDsb)
    queryClient.setQueryData(dsbKeys.slug('second'), { title: 'second baseline' } as TDsb)

    const firstStore = createDsbShellStore({ title: 'first baseline' } as TDsbEditableFields)
    firstStore.edit('title', 'submitted title')
    const secondStore = createDsbShellStore({ title: 'second baseline' } as TDsbEditableFields)
    const responseData = { confirmed: true }

    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
    )
    const { result, rerender } = renderHook(({ community }) => useDsbSaveRunner({ community }), {
      initialProps: { community: 'first' },
      wrapper,
    })
    const request: TDsbSaveExecution = {
      community: 'first',
      demoMode: false,
      dashboardStore: firstStore,
      execute: vi.fn(),
      schema: DUMMY_SCHEMA,
      params: { community: 'first', title: 'submitted title' },
      field: 'title' as TDsbSaveExecution['field'],
      savedFields: ['title'],
      submitted: { title: 'submitted title' } as Partial<TDsbFieldMap>,
      readConfirmed: () => ({ title: 'confirmed title' }),
      afterConfirmed: vi.fn(),
    }

    act(() => result.current.save(request))
    await waitFor(() => expect(mocks.runCmdIntent).toHaveBeenCalledTimes(1))
    rerender({ community: 'second' })
    expect(result.current.isPending).toBe(false)

    await waitFor(() => {
      // Mutation responses never seed the dsb query cache (§140): the shared
      // cache is refreshed by the current query, not by the save result.
      expect(queryClient.getQueryData<TDsb>(dsbKeys.slug('first'))?.title).toBe('first baseline')
      expect(queryClient.getQueryData<TDsb>(dsbKeys.slug('second'))?.title).toBe('second baseline')
      expect(firstStore.original.title).toBe('confirmed title')
      expect(secondStore.original.title).toBe('second baseline')
      expect(request.afterConfirmed).toHaveBeenCalledWith(responseData)
    })
  })

  it('keeps Demo saves local and leaves the shared Dsb Query unchanged', async () => {
    const queryClient = new QueryClient({
      defaultOptions: { mutations: { retry: false }, queries: { retry: false } },
    })
    queryClient.setQueryData(dsbKeys.slug('home'), { title: 'server title' } as TDsb)
    const demoStore = createDsbShellStore({ title: 'server title' } as TDsbEditableFields)
    demoStore.edit('title', 'local demo title')
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
    )
    const { result } = renderHook(() => useDsbSaveRunner({ community: 'home' }), { wrapper })

    act(() =>
      result.current.save({
        community: 'home',
        demoMode: true,
        dashboardStore: demoStore,
        execute: vi.fn(),
        schema: DUMMY_SCHEMA,
        params: { community: 'home', title: 'local demo title' },
        field: 'title' as TDsbSaveExecution['field'],
        savedFields: ['title'],
        submitted: { title: 'local demo title' } as Partial<TDsbFieldMap>,
      }),
    )

    await waitFor(() => expect(readDemoFields('home').title).toBe('local demo title'))
    expect(queryClient.getQueryData<TDsb>(dsbKeys.slug('home'))?.title).toBe('server title')
    expect(demoStore.original.title).toBe('local demo title')
    expect(mocks.executeCommand).not.toHaveBeenCalled()
    expect(mocks.runCmdIntent).not.toHaveBeenCalled()
  })
})
