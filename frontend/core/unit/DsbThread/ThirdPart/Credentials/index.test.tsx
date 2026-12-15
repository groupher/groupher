import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import { createCredential, pagedCredentials, revokeCredential } from '~/schemas/pages/credentials'

import Credentials from '.'
import GrantAdder from './GrantAdder'
import GrantEditor from './GrantEditor'

const request = vi.hoisted(() => vi.fn())
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/query', async () => ({
  Q: { credential: (await import('~/query/credentials')).credentialQueries },
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/ui/Modal', () => ({
  default: ({ children, onClose }: { children: ReactNode; onClose: () => void }) => (
    <dialog open>
      <button type='button' onClick={onClose}>
        Close
      </button>
      {children}
    </dialog>
  ),
}))
vi.mock('~/hooks/useClipboard', () => ({ default: () => [{}, vi.fn()] }))

it('refreshes the actual credential list after creating and revoking a credential', async () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const expiresAt = new Date(Date.now() + 86400000).toISOString()
  const card = {
    id: '1',
    name: 'Demo',
    issuedAt: new Date().toISOString(),
    canUpdate: false,
    type: 'MANUAL',
    prefix: 'mcp_demo',
    canRotate: true,
    expiresAt,
    grants: [],
    issuer: { login: 'owner' },
    status: 'ACTIVE',
    canRevokeCredential: true,
  }
  let entries: (typeof card)[] = []
  let loads = 0
  request.mockImplementation(async (document) => {
    if (document === pagedCredentials) {
      loads++
      return { pagedCredentials: { entries, totalCount: entries.length } }
    }
    if (document === createCredential) {
      entries = [
        card,
        {
          ...card,
          name: 'CLI',
          id: '2',
          type: 'OAUTH',
          prefix: '',
          canRotate: false,
          canUpdate: true,
        },
      ]
      return { createCredential: { token: 'test' } }
    }
    if (document === revokeCredential) {
      entries = [{ ...card, status: 'REVOKED' }]
      return { revokeCredential: entries[0] }
    }
    return { credentialGrantOptions: [] }
  })
  const { unmount } = render(
    <QueryClientProvider client={client}>
      <Credentials
        mode='MCP'
        community='home'
        accountScope='owner'
        tPrefix='dsb.mcp'
        allowEmptyPermissions
      />
    </QueryClientProvider>,
  )
  await screen.findByText('dsb.mcp.empty')
  expect(loads).toBe(1)
  expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.create_manual' }))
  await within(await screen.findByRole('dialog')).findByLabelText('dsb.mcp.name')
  fireEvent.click(screen.getByLabelText('dsb.mcp.no_community'))
  fireEvent.change(screen.getByLabelText('dsb.mcp.name'), { target: { value: 'Demo' } })
  fireEvent.change(screen.getByLabelText('dsb.mcp.expires'), {
    target: { value: new Date(Date.now() + 7 * 86400000).toISOString().slice(0, 16) },
  })
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.create' }))
  await screen.findByText(/OAuth/)
  expect(screen.getByRole('button', { name: 'dsb.mcp.rotate Demo' })).toBeTruthy()
  expect(screen.queryByRole('button', { name: 'dsb.mcp.rotate CLI' })).toBeNull()
  expect(screen.getByText('dsb.mcp.token_ready')).toBeTruthy()
  expect(screen.getByDisplayValue('test')).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: 'Close' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.create_manual' }))
  await within(await screen.findByRole('dialog')).findByLabelText('dsb.mcp.name')
  expect(screen.queryByDisplayValue('test')).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: 'Close' }))
  expect(screen.getByText('#2')).toBeTruthy()
  expect(screen.getByText('dsb.mcp.unused')).toBeTruthy()
  expect(screen.getByText('dsb.mcp.grant_notice')).toBeTruthy()
  expect(screen.getByRole('button', { name: 'dsb.mcp.revoke CLI #2' })).toBeTruthy()
  fireEvent.click(await screen.findByRole('button', { name: 'dsb.mcp.revoke Demo' }))
  await screen.findByText('dsb.mcp.revoked')
  await waitFor(() => expect(loads).toBe(3))
  unmount()
  client.clear()
})

it('renders a delayed ACTIVE snapshot as expired, including when it arrives again', async () => {
  vi.useFakeTimers({ toFake: ['Date'] })
  const start = Date.UTC(2026, 11, 12)
  vi.setSystemTime(start)
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const card = {
    id: '1',
    isOwner: true,
    name: 'Owner card',
    issuer: { login: 'owner' },
    expiresAt: new Date(start + 1000).toISOString(),
    grants: [
      { id: 'g', community: { slug: 'home' }, permissions: {}, canRevoke: true, canUpdate: true },
    ],
    status: 'ACTIVE',
    canRevokeCredential: true,
    canUpdate: true,
    canRotate: true,
  }
  const entries = [
    card,
    {
      ...card,
      id: '2',
      isOwner: false,
      name: 'Other card',
      canUpdate: false,
      canRotate: false,
    },
    { ...card, id: '3', name: 'Revoked card', status: 'REVOKED' },
  ]
  const delayed = Promise.withResolvers<void>()
  let loads = 0
  request.mockImplementation(async (document) => {
    if (document === pagedCredentials) {
      loads++
      await delayed.promise
      return { pagedCredentials: { entries, totalCount: entries.length } }
    }
    return { credentialGrantOptions: [], credentialCommunities: [] }
  })
  const { unmount } = render(
    <QueryClientProvider client={client}>
      <Credentials
        mode='MCP'
        community='home'
        accountScope='owner'
        tPrefix='dsb.mcp'
        allowEmptyPermissions
      />
    </QueryClientProvider>,
  )
  try {
    await waitFor(() => expect(loads).toBe(1))
    vi.setSystemTime(start + 1001)
    await act(async () => delayed.resolve())
    const assertExpired = () => {
      const [owner, other, revoked] = screen.getAllByRole('article').map((row) => within(row))
      expect(owner.getByText('dsb.mcp.expired')).toBeInTheDocument()
      expect(owner.getByRole('button', { name: 'dsb.mcp.revoke Owner card' })).toBeEnabled()
      expect(owner.getAllByRole('button')).toHaveLength(1)
      expect(other.getByText('dsb.mcp.expired')).toBeInTheDocument()
      expect(other.queryByRole('button')).not.toBeInTheDocument()
      expect(revoked.getByText('dsb.mcp.revoked')).toBeInTheDocument()
      expect(revoked.queryByRole('button')).not.toBeInTheDocument()
    }
    await waitFor(assertExpired)
    expect(loads).toBe(1)
    await act(async () => {
      await client.refetchQueries({ queryKey: ['credential', 'MCP', 'owner', 'list'] })
    })
    assertExpired()
    expect(loads).toBe(2)
  } finally {
    unmount()
    client.clear()
    vi.useRealTimers()
  }
})

it('discards cancelled changes, preserves locked permissions and resets the next community', async () => {
  const client = new QueryClient()
  request.mockImplementation(async () => ({
    credentialGrantOptions: [{ action: 'analysis.web.read', requires: [] }],
    credentialCommunities: [{ slug: 'home' }, { slug: 'other' }],
  }))
  const props = {
    mode: 'MCP',
    credentialId: '1',
    accountScope: 'owner',
    tPrefix: 'dsb.mcp',
    onSaved: vi.fn(),
  } as const
  const { unmount } = render(
    <QueryClientProvider client={client}>
      <GrantEditor
        {...props}
        grant={{
          id: 'grant',
          community: { slug: 'home' },
          permissions: { 'analysis.web.read': true, 'admin.invite': true },
        }}
      />
      <GrantAdder {...props} existing={[]} />
    </QueryClientProvider>,
  )
  const edit = () => fireEvent.click(screen.getByText('dsb.mcp.edit_permissions'))
  edit()
  fireEvent.click(await screen.findByLabelText('analysis.web.read'))
  fireEvent.click(screen.getByText('dsb.mcp.cancel'))
  edit()
  expect(((await screen.findByLabelText('analysis.web.read')) as HTMLInputElement).checked).toBe(
    true,
  )
  expect((screen.getByLabelText(/admin.invite/) as HTMLInputElement).disabled).toBe(true)
  fireEvent.click(screen.getByText('dsb.mcp.cancel'))
  const select = await screen.findByRole('combobox')
  fireEvent.change(select, { target: { value: 'home' } })
  fireEvent.click(await screen.findByLabelText('analysis.web.read'))
  fireEvent.change(select, { target: { value: 'other' } })
  expect(((await screen.findByLabelText('analysis.web.read')) as HTMLInputElement).checked).toBe(
    false,
  )
  fireEvent.click(screen.getByText('dsb.mcp.add'))
  await waitFor(() => expect(props.onSaved).toHaveBeenCalledOnce())
  expect(request).toHaveBeenCalledWith(
    expect.anything(),
    { id: '1', community: 'other', permissions: '{}' },
    { accountScope: 'owner' },
  )
  unmount()
  client.clear()
})

it('keeps API credential creation inline and requires permissions', async () => {
  const client = new QueryClient()
  request.mockImplementation(async (document) =>
    document === pagedCredentials
      ? { pagedCredentials: { entries: [], totalCount: 0 } }
      : { credentialGrantOptions: [] },
  )
  const { unmount } = render(
    <QueryClientProvider client={client}>
      <Credentials
        mode='API'
        community='home'
        accountScope='owner'
        tPrefix='dsb.api_tokens'
        allowEmptyPermissions={false}
      />
    </QueryClientProvider>,
  )
  await screen.findByLabelText('dsb.api_tokens.name')
  expect(screen.queryByRole('dialog')).toBeNull()
  expect(screen.getByRole('button', { name: 'dsb.api_tokens.create' })).toBeDisabled()
  unmount()
  client.clear()
})

it.each(['API', 'MCP'] as const)(
  'retries a failed %s list without exposing GraphQL details',
  async (mode) => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    let loads = 0
    request.mockImplementation(async (document) => {
      if (document !== pagedCredentials) return { credentialGrantOptions: [] }
      if (++loads === 1) throw new Error('Unknown type CredentialMode')
      return { pagedCredentials: { entries: [], totalCount: 0 } }
    })
    const tPrefix = mode === 'API' ? 'dsb.api_tokens' : 'dsb.mcp'
    const { unmount } = render(
      <QueryClientProvider client={client}>
        <Credentials
          mode={mode}
          community='home'
          accountScope='owner'
          tPrefix={tPrefix}
          allowEmptyPermissions={mode === 'MCP'}
        />
      </QueryClientProvider>,
    )
    expect(await screen.findByRole('alert')).toHaveTextContent('dsb.credentials.load_failed')
    expect(screen.queryByText(/CredentialMode/)).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'dsb.credentials.retry' }))
    await screen.findByText(tPrefix + '.empty')
    expect(screen.queryByRole('alert')).toBeNull()
    expect(loads).toBe(2)
    unmount()
    client.clear()
  },
)
