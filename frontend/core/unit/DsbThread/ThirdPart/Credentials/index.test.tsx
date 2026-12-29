import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import {
  createCredential,
  pagedCredentials,
  revokeCredential,
  rotateCredential,
} from '~/schemas/pages/credentials'

import Credentials from '.'
import AgentLogo from './AgentLogo'
import GrantAdder from './GrantAdder'
import GrantEditor from './GrantEditor'

vi.mock('~/hooks/useTwBelt', () => ({ default: () => new Proxy({}, { get: () => () => '' }) }))
vi.mock('~/Img', () => ({ default: ({ src }: { src: string }) => <img src={src} alt='' /> }))
vi.mock('~/ui/Buttons/CopyButton', () => ({ default: () => null }))
const request = vi.hoisted(() => vi.fn())
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/query', async () => ({
  Q: { credential: (await import('~/query/credentials')).credentialQueries },
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/ui/Tooltip', () => ({ default: ({ children }: { children: ReactNode }) => children }))
vi.mock('~/ui/Drawer', () => ({
  default: ({ children, suspended }: { children: ReactNode; suspended?: boolean }) => (
    <div hidden={suspended}>{children}</div>
  ),
}))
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

it('preserves an unsaved grant across a delayed rotation and refreshes credential changes', async () => {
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
  const cli = {
    ...card,
    name: 'CLI',
    id: '2',
    type: 'OAUTH',
    prefix: '',
    canRotate: false,
    canUpdate: true,
    grants: [{ id: 'grant', community: { slug: 'home' }, permissions: {}, canUpdate: true }],
  }
  let entries: (typeof card | typeof cli)[] = []
  let loads = 0
  const refreshAfterRotation = Promise.withResolvers<void>()
  const secondCreation = Promise.withResolvers<void>()
  const rotation = Promise.withResolvers<void>()
  let creates = 0
  request.mockImplementation(async (document) => {
    if (document === pagedCredentials) {
      loads++
      if (loads === 4) await refreshAfterRotation.promise
      return { pagedCredentials: { entries, totalCount: entries.length } }
    }
    if (document === createCredential) {
      if (++creates === 2) await secondCreation.promise
      entries = [card, cli]
      return { createCredential: { token: 'test' } }
    }
    if (document === rotateCredential) {
      await rotation.promise
      return { rotateCredential: { token: 'rotated-test' } }
    }
    if (document === revokeCredential) {
      entries = [{ ...card, status: 'REVOKED' }]
      return { revokeCredential: entries[0] }
    }
    return { credentialGrantOptions: [{ action: 'analysis.web.read', requires: [] }] }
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
  expect(screen.getByRole('button', { name: 'dsb.mcp.guide' })).toBeInTheDocument()
  const advanced = screen.getByText('dsb.mcp.advanced')
  expect(advanced.closest('details')).not.toHaveAttribute('open')
  fireEvent.click(advanced)
  expect(loads).toBe(1)
  expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.create_button' }))
  await within(await screen.findByRole('dialog')).findByLabelText('dsb.mcp.name')
  fireEvent.click(screen.getByLabelText('dsb.mcp.no_community'))
  fireEvent.change(screen.getByLabelText('dsb.mcp.name'), { target: { value: 'Demo' } })
  fireEvent.change(screen.getByLabelText('dsb.mcp.expires'), {
    target: { value: new Date(Date.now() + 7 * 86400000).toISOString().slice(0, 16) },
  })
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.create' }))
  await screen.findByText('CLI')
  expect(screen.getByText('dsb.mcp.token_ready')).toBeTruthy()
  expect(screen.getByDisplayValue('test')).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: 'Close' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.create_button' }))
  await within(await screen.findByRole('dialog')).findByLabelText('dsb.mcp.name')
  expect(screen.queryByDisplayValue('test')).toBeNull()
  fireEvent.click(screen.getByLabelText('dsb.mcp.no_community'))
  fireEvent.change(screen.getByLabelText('dsb.mcp.name'), { target: { value: 'Second' } })
  fireEvent.change(screen.getByLabelText('dsb.mcp.expires'), {
    target: { value: new Date(Date.now() + 7 * 86400000).toISOString().slice(0, 16) },
  })
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.create' }))
  await waitFor(() => expect(creates).toBe(2))
  fireEvent.click(screen.getByRole('button', { name: 'Close' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.details CLI #2' }))
  expect(screen.getByText('#2')).toBeInTheDocument()
  await act(async () => secondCreation.resolve())
  expect(await screen.findByDisplayValue('test')).toBeInTheDocument()
  expect(screen.queryByRole('dialog', { name: 'dsb.mcp.details' })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: 'Close' }))
  expect(screen.queryByRole('button', { name: 'dsb.mcp.rotate CLI' })).toBeNull()
  expect(screen.getByText('#2')).toBeTruthy()
  expect(within(screen.getByRole('dialog')).getByText('dsb.mcp.unused')).toBeTruthy()
  expect(screen.getByText('dsb.mcp.grant_notice')).toBeTruthy()
  expect(screen.getByRole('button', { name: 'dsb.mcp.revoke CLI #2' })).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.close' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.details Demo #1' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.rotate Demo' }))
  await waitFor(() =>
    expect(request).toHaveBeenCalledWith(rotateCredential, { id: '1' }, { accountScope: 'owner' }),
  )
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.close' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.details CLI #2' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.edit_permissions' }))
  const draft = await screen.findByRole('checkbox', { name: 'passport.analysis.web.read' })
  expect(draft).not.toBeChecked()
  fireEvent.click(draft)
  expect(draft).toBeChecked()

  await act(async () => rotation.resolve())
  expect(await screen.findByDisplayValue('rotated-test')).toBeInTheDocument()
  expect(screen.queryByRole('checkbox', { name: 'passport.analysis.web.read' })).toBeNull()
  expect(loads).toBe(4)
  fireEvent.click(screen.getByRole('button', { name: 'Close' }))
  expect(screen.getByRole('checkbox', { name: 'passport.analysis.web.read' })).toBeChecked()
  await act(async () => refreshAfterRotation.resolve())
  expect(screen.getByRole('checkbox', { name: 'passport.analysis.web.read' })).toBeChecked()
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.close' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.mcp.details Demo #1' }))
  fireEvent.click(await screen.findByRole('button', { name: 'dsb.mcp.revoke Demo' }))
  await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  expect((await screen.findByText('dsb.mcp.revoked')).closest('details')).not.toHaveAttribute(
    'open',
  )
  await waitFor(() => expect(loads).toBe(5))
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
    fireEvent.click(await screen.findByText(/dsb.mcp.history/))
    const assertExpired = () => {
      const [owner, other, revoked] = screen.getAllByRole('article').map((row) => within(row))
      expect(owner.getByText('dsb.mcp.expired')).toBeInTheDocument()
      expect(other.getByText('dsb.mcp.expired')).toBeInTheDocument()
      expect(revoked.getByText('dsb.mcp.revoked')).toBeInTheDocument()
      for (const row of [owner, other, revoked]) {
        fireEvent.click(row.getByRole('button'))
        const drawer = within(screen.getByRole('dialog'))
        expect(drawer.queryByText('dsb.mcp.rotate')).toBeNull()
        if (row === owner)
          expect(drawer.getByRole('button', { name: 'dsb.mcp.revoke Owner card' })).toBeEnabled()
        else expect(drawer.queryByText('dsb.mcp.revoke')).toBeNull()
        fireEvent.click(drawer.getByRole('button', { name: 'dsb.mcp.close' }))
      }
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
  fireEvent.click(await screen.findByLabelText('passport.analysis.web.read'))
  fireEvent.click(screen.getByText('dsb.mcp.cancel'))
  edit()
  expect(
    ((await screen.findByLabelText('passport.analysis.web.read')) as HTMLInputElement).checked,
  ).toBe(true)
  expect((screen.getByLabelText(/admin.invite/) as HTMLInputElement).disabled).toBe(true)
  fireEvent.click(screen.getByText('dsb.mcp.cancel'))
  const select = await screen.findByRole('combobox')
  fireEvent.change(select, { target: { value: 'home' } })
  fireEvent.click(await screen.findByLabelText('passport.analysis.web.read'))
  fireEvent.change(select, { target: { value: 'other' } })
  expect(
    ((await screen.findByLabelText('passport.analysis.web.read')) as HTMLInputElement).checked,
  ).toBe(false)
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

it('shows the community logo and counts only enabled permissions before opening details', async () => {
  const client = new QueryClient()
  const grant = {
    id: 'g',
    community: { slug: 'home', title: 'Home', logo: 'https://example.com/home.png' },
    permissions: { 'analysis.web.read': true, 'admin.invite': false },
  }
  const entry = {
    id: '1',
    name: 'CLI',
    type: 'OAUTH',
    status: 'ACTIVE',
    issuer: { login: 'owner' },
    expiresAt: new Date(Date.now() + 86400000).toISOString(),
    grants: [grant],
  }
  request.mockResolvedValue({
    pagedCredentials: { entries: [entry], totalCount: 1 },
    credentialCommunities: [],
    credentialGrantOptions: [],
  })
  render(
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
  const card = await screen.findByRole('article')
  expect(card).toHaveTextContent('1 dsb.mcp.permission')
  expect(card.querySelector('img')?.src).toContain('home.png')
  expect(screen.queryByRole('dialog')).toBeNull()
  fireEvent.click(within(card).getByRole('button'))
  expect(screen.getByRole('dialog')).toHaveTextContent('passport.analysis.web.read')
  expect(screen.getByRole('dialog')).not.toHaveTextContent('admin.invite')
  client.clear()
})

it('only brands recognized OAuth clients', () => {
  const { container, rerender } = render(<AgentLogo name='Codex CLI' type='OAUTH' />)
  expect(container.querySelector('svg use')).toHaveAttribute(
    'href',
    '/icons/logos.sprite.svg#Codex',
  )
  expect(container.querySelector('img')).toBeNull()
  rerender(<AgentLogo name='Codex CLI' type='MANUAL' />)
  expect(container.querySelector('svg use[href$="#Codex"]')).toBeNull()
  rerender(<AgentLogo name='Custom Codex CLI' type='OAUTH' />)
  expect(container.querySelector('svg use[href$="#Codex"]')).toBeNull()
})

it('reuses the published sprite for multiple connected apps with the same logo', () => {
  const { container } = render(
    <>
      <AgentLogo name='Codex CLI' type='OAUTH' />
      <AgentLogo name='Codex CLI' type='OAUTH' />
    </>,
  )
  const references = container.querySelectorAll(
    'svg[aria-hidden="true"] use[href="/icons/logos.sprite.svg#Codex"]',
  )
  expect(references).toHaveLength(2)
})
