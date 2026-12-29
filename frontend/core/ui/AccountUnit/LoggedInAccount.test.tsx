import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import type { ReactNode } from 'react'
import { afterEach, expect, it, vi } from 'vitest'

import type { TUser } from '~/spec'

import LoggedInAccount from './LoggedInAccount'

const account = vi.hoisted(() => ({
  scope: null as string | null,
  summary: vi.fn(async (_scope: string) => ({ unreadTotalCount: 3 })),
}))

vi.mock('@groupher/icons/site', () => ({
  Command: () => null,
  Create: () => null,
  Desktop: () => null,
  Settings: () => null,
  SignOut: () => null,
}))
vi.mock('@tanstack/react-router', () => ({ useRouter: () => ({}) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/Img', () => ({ default: () => null }))
vi.mock('~/oauth', () => ({ signOut: vi.fn() }))
vi.mock('~/platform', () => ({ Link: () => null }))
vi.mock('~/query/inbox', () => ({
  inboxSummary: (scope: string) => ({
    queryKey: ['test-mailbox', scope],
    queryFn: () => account.summary(scope),
  }),
}))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: account.scope }) }))
vi.mock('~/ui/ImgFallback', () => ({ default: () => null }))
vi.mock('~/ui/ThemeSwitch', () => ({ default: () => null }))
vi.mock('~/ui/Tooltip', () => ({ default: ({ content }: { content: ReactNode }) => content }))
vi.mock('~/unit/AccountConnections', () => ({ default: () => null }))
vi.mock('~/unit/AccountSessionDrawer', () => ({ default: () => null }))
vi.mock('~/unit/AlertWall/MyReports', () => ({ default: () => null }))
vi.mock('./Inbox', () => ({ default: ({ scope }: { scope: string }) => <div>{scope}</div> }))
vi.mock('./salon/logged_in_account', () => ({ default: () => ({}), cn: () => '' }))

const user = { login: 'member', nickname: 'Member' } as TUser

function view() {
  const client = new QueryClient()
  const accountMenu = () => (
    <QueryClientProvider client={client}>
      <LoggedInAccount user={user} />
    </QueryClientProvider>
  )
  const result = render(accountMenu())
  return () => result.rerender(accountMenu())
}

afterEach(() => {
  cleanup()
  vi.unstubAllEnvs()
  vi.clearAllMocks()
  account.scope = null
})

it.each([
  { dev: false, mode: 'production' },
  { dev: true, mode: 'development' },
])('opens the inbox in $mode', async ({ dev, mode }) => {
  vi.stubEnv('DEV', dev)
  vi.stubEnv('MODE', mode)
  account.scope = 'user:a'
  view()

  fireEvent.click(await screen.findByRole('button', { name: /inbox.title.*3/ }))
  expect(screen.getByText('user:a')).toBeInTheDocument()
  expect(account.summary).toHaveBeenCalledWith('user:a')
})

it('requests only the current authenticated scope and closes the old inbox', async () => {
  const rerender = view()
  expect(account.summary).not.toHaveBeenCalled()

  account.scope = 'user:a'
  rerender()
  fireEvent.click(await screen.findByRole('button', { name: /inbox.title.*3/ }))
  expect(screen.getByText('user:a')).toBeInTheDocument()

  account.scope = 'user:b'
  rerender()
  expect(screen.queryByText('user:a')).toBeNull()
  expect(screen.queryByText('3')).toBeNull()
  await screen.findByRole('button', { name: /inbox.title.*3/ })

  account.scope = null
  rerender()
  expect(screen.queryByRole('button', { name: /inbox.title/ })).toBeNull()
  expect(account.summary.mock.calls).toEqual([['user:a'], ['user:b']])
})
