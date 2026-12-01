import { QueryClient, QueryClientProvider, useQuery } from '@tanstack/react-query'
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'

import { FIELDS } from '~/constant/dsb-fields'
import { readDemoFields } from '~/stores/dsbShell/demoFields'
import DsbShellProvider from '~/stores/dsbShell/provider'

import PagiModeSettings from './Settings'

const state = vi.hoisted(() => ({
  request: vi.fn(),
  readDashboard: vi.fn(),
  accountScope: 'user:test' as string | null,
}))

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: state.request }))
vi.mock('~/query', () => ({ dsbKeys: { slug: (slug: string) => ['dsb', slug] } }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'xx' }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: state.accountScope }) }))
vi.mock('~/stores/dsb/hooks', () => ({
  default: () => ({ pagiMode: 'PAGE', pagiMobileMode: 'INFINITE_SCROLL', pagiRevision: 4 }),
}))
vi.mock('~/query/mutation/cmdIntent', async (importOriginal) => ({
  ...(await importOriginal<typeof import('~/query/mutation/cmdIntent')>()),
  runCmdIntent: (args: {
    executor: (intent: { commandId: string; input: unknown }) => unknown
    input: unknown
  }) => args.executor({ commandId: 'pagination-command', input: args.input }),
}))

beforeEach(() => window.localStorage.clear())

afterEach(() => {
  state.accountScope = 'user:test'
  state.readDashboard.mockReset()
  state.request.mockReset()
})

const DashboardQuery = () => {
  useQuery({ queryKey: ['dsb', 'xx'], queryFn: state.readDashboard, staleTime: Infinity })
  return <PagiModeSettings />
}

const renderSettings = (demoMode: boolean) => {
  const client = new QueryClient()
  client.setQueryData(['dsb', 'xx'], {
    pagiMode: 'PAGE',
    pagiMobileMode: 'INFINITE_SCROLL',
    pagiRevision: 4,
  })

  render(
    <QueryClientProvider client={client}>
      <DsbShellProvider
        community='xx'
        demoMode={demoMode}
        initialData={{
          ...FIELDS,
          pagiMode: 'PAGE',
          pagiMobileMode: 'INFINITE_SCROLL',
          pagiRevision: 4,
        }}
      >
        <DashboardQuery />
      </DsbShellProvider>
    </QueryClientProvider>,
  )

  return client
}

const chooseModes = () => {
  fireEvent.click(
    within(screen.getByRole('group', { name: 'dsb.pagi.desktop' })).getByRole('radio', {
      name: 'dsb.pagi.infinite_scroll',
    }),
  )
  fireEvent.click(
    within(screen.getByRole('group', { name: 'dsb.pagi.mobile' })).getByRole('radio', {
      name: 'dsb.pagi.load_more',
    }),
  )
}

it('saves one community mode with revision and refreshes the canonical dashboard owner', async () => {
  const client = renderSettings(false)
  state.request.mockResolvedValue({
    updateDashboardPagiMode: {
      pagiMode: 'INFINITE_SCROLL',
      pagiMobileMode: 'LOAD_MORE',
      pagiRevision: 5,
    },
  })

  state.readDashboard.mockResolvedValue({
    pagiMode: 'INFINITE_SCROLL',
    pagiMobileMode: 'LOAD_MORE',
    pagiRevision: 5,
  })

  expect(screen.getAllByRole('radio')).toHaveLength(6)
  chooseModes()

  const saveButton = screen.getByRole('button', { name: 'dsb.pagi.save' })
  await waitFor(() => expect(saveButton).toBeEnabled())
  fireEvent.click(saveButton)

  await waitFor(() => expect(state.request).toHaveBeenCalledTimes(1))
  expect(state.request.mock.calls[0][1]).toEqual({
    community: 'xx',
    mode: 'INFINITE_SCROLL',
    mobileMode: 'LOAD_MORE',
    expectedRevision: 4,
    commandId: 'pagination-command',
  })
  await waitFor(() =>
    expect(client.getQueryData(['dsb', 'xx'])).toMatchObject({
      pagiMode: 'INFINITE_SCROLL',
      pagiMobileMode: 'LOAD_MORE',
      pagiRevision: 5,
    }),
  )
  expect(state.request.mock.calls[0][1]).not.toHaveProperty('surface')
  expect(state.request.mock.calls[0][1]).not.toHaveProperty('config')
})

it('saves Demo pagination locally without an account scope', async () => {
  window.localStorage.clear()
  state.request.mockReset()
  state.accountScope = null
  const client = renderSettings(true)

  chooseModes()

  const saveButton = screen.getByRole('button', { name: 'dsb.pagi.save' })
  await waitFor(() => expect(saveButton).toBeEnabled())
  fireEvent.click(saveButton)

  await waitFor(() =>
    expect(readDemoFields('xx')).toMatchObject({
      pagiMode: 'INFINITE_SCROLL',
      pagiMobileMode: 'LOAD_MORE',
    }),
  )
  expect(client.getQueryData(['dsb', 'xx'])).toMatchObject({
    pagiMode: 'PAGE',
    pagiMobileMode: 'INFINITE_SCROLL',
    pagiRevision: 4,
  })
  expect(state.request).not.toHaveBeenCalled()
})

it('waits for the account before saving, so a lost response stays recoverable', async () => {
  state.accountScope = null
  state.request.mockReset()
  renderSettings(false)

  chooseModes()

  const saveButton = screen.getByRole('button', { name: 'dsb.pagi.save' })
  expect(saveButton).toBeDisabled()
  fireEvent.click(saveButton)
  expect(state.request).not.toHaveBeenCalled()

  state.accountScope = 'user:test'
})

it('keeps the newer dashboard when an older save response arrives late', async () => {
  const client = renderSettings(false)
  const response = Promise.withResolvers<unknown>()
  state.request.mockReturnValue(response.promise)
  chooseModes()

  const saveButton = screen.getByRole('button', { name: 'dsb.pagi.save' })
  await waitFor(() => expect(saveButton).toBeEnabled())
  fireEvent.click(saveButton)
  await waitFor(() => expect(state.request).toHaveBeenCalledOnce())

  const newer = { pagiMode: 'LOAD_MORE', pagiMobileMode: 'PAGE', pagiRevision: 6 }
  act(() => {
    client.setQueryData(['dsb', 'xx'], newer)
  })
  state.readDashboard.mockResolvedValue(newer)
  const observedRevisions: number[] = []
  const unsubscribe = client.getQueryCache().subscribe(({ query }) => {
    const dashboard = query.state.data as typeof newer | undefined
    if (dashboard) observedRevisions.push(dashboard.pagiRevision)
  })

  await act(async () => {
    response.resolve({
      updateDashboardPagiMode: {
        pagiMode: 'INFINITE_SCROLL',
        pagiMobileMode: 'LOAD_MORE',
        pagiRevision: 5,
      },
    })
  })

  await waitFor(() => expect(saveButton).toHaveAttribute('aria-busy', 'false'))
  expect(state.readDashboard).toHaveBeenCalledOnce()
  expect(client.getQueryData(['dsb', 'xx'])).toEqual(newer)
  expect(observedRevisions).not.toContain(5)
  expect(
    within(screen.getByRole('group', { name: 'dsb.pagi.desktop' })).getByRole('radio', {
      name: 'dsb.pagi.load_more',
    }),
  ).toBeChecked()
  unsubscribe()
})
