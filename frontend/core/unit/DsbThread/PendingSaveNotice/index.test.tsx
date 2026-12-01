import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'
import { describe, expect, it, vi } from 'vitest'

import { toast } from '~/ui/Toaster'

import PendingSaveNotice from '.'

const mocks = vi.hoisted(() => ({
  accountScope: 'user:alice' as string | null,
  slug: 'acme' as string | null,
  findDashboardIntents: vi.fn(),
  retryDashboardIntent: vi.fn(),
  invalidate: vi.fn(),
  toast: vi.fn(),
  subscribeCmdIntentChanges: vi.fn(() => () => {}),
  nextCmdIntentLeaseExpiry: vi.fn(async () => null),
  isCmdIntentRetryable: vi.fn((_intent?: unknown) => true),
}))

vi.mock('~/stores/account/hooks', () => ({
  default: () => ({ accountScope: mocks.accountScope }),
}))
vi.mock('~/stores/community/hooks', () => ({
  default: () => ({ slug: mocks.slug }),
}))
vi.mock('@tanstack/react-query', () => ({
  useQueryClient: () => ({ id: 'query-client' }),
}))
vi.mock('~/query/mutation/cmdIntent', async (importOriginal) => ({
  ...(await importOriginal<typeof import('~/query/mutation/cmdIntent')>()),
  subscribeCmdIntentChanges: mocks.subscribeCmdIntentChanges,
  nextCmdIntentLeaseExpiry: mocks.nextCmdIntentLeaseExpiry,
  isCmdIntentRetryable: mocks.isCmdIntentRetryable,
}))
vi.mock('~/query/mutation/cmdIntent/dashboardRecovery', () => ({
  findDashboardIntents: mocks.findDashboardIntents,
  retryDashboardIntent: mocks.retryDashboardIntent,
}))
vi.mock('~/query/invalidation', () => ({
  invalidate: mocks.invalidate,
  QueryInvalidation: {
    community: { dashboard: (community: string) => ['dsb', community] },
    article: { tagGroups: (community: string, thread: string) => ['tagGroups', community, thread] },
  },
}))
vi.mock('~/hooks/useTrans', () => ({
  default: () => ({
    t: (key: string, params?: Record<string, string | number>) =>
      ({
        'dsb.pending_save.hint': 'Some saves were not confirmed',
        'dsb.pending_save.retry': 'Retry',
        'dsb.pending_save.retry_failed': 'Retry failed',
        'dsb.pending_save.stale': 'Some saves were already resolved; the list was refreshed.',
        'dsb.pending_save.parked': 'Review {count} unconfirmed saves',
      })[key]?.replace('{count}', String(params?.count ?? '')) || key,
  }),
}))
vi.mock('~/ui/Toaster', () => ({ toast: mocks.toast }))
vi.mock('~/ui/Buttons/Button', () => ({
  default: ({
    children,
    loading,
    onClick,
  }: {
    children: ReactNode
    loading?: boolean
    onClick?: () => void
  }) => (
    <button type='button' aria-busy={loading} onClick={onClick}>
      {children}
    </button>
  ),
}))
vi.mock('./salon', () => ({
  cn: (...values: unknown[]) => values.filter(Boolean).join(' '),
  default: () => new Proxy<Record<string, string>>({}, { get: (_, key) => String(key) }),
}))

describe('PendingSaveNotice', () => {
  it('retries every pending command with its persisted command id', async () => {
    // Newest first, as the repository lists them; replay must be oldest first.
    mocks.findDashboardIntents.mockResolvedValue([
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-save',
        operation: 'dashboard.save_custom_theme_preset',
        createdAt: 300,
      },
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme:POST',
        target: { community: 'acme', thread: 'POST' },
        commandId: 'cmd-tags',
        operation: 'tags.reindex_across_groups',
        createdAt: 100,
      },
    ])
    mocks.retryDashboardIntent.mockResolvedValue({ result: {} })

    render(<PendingSaveNotice />)

    const retry = await screen.findByRole('button', { name: 'Retry' })
    fireEvent.click(retry)

    await waitFor(() => expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(2))
    expect(mocks.retryDashboardIntent).toHaveBeenNthCalledWith(1, 'user:alice', 'cmd-tags', {
      signal: expect.any(AbortSignal),
    })
    expect(mocks.retryDashboardIntent).toHaveBeenNthCalledWith(2, 'user:alice', 'cmd-save', {
      signal: expect.any(AbortSignal),
    })
    expect(mocks.invalidate).toHaveBeenCalledWith({ id: 'query-client' }, [
      'tagGroups',
      'acme',
      'POST',
    ])
    expect(mocks.invalidate).toHaveBeenCalledWith({ id: 'query-client' }, ['dsb', 'acme'])
  })

  it('separates retryable commands from parked ones that need review', async () => {
    mocks.findDashboardIntents.mockResolvedValue([
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-retry',
        operation: 'dashboard.update_section',
      },
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-parked',
        operation: 'dashboard.update_section',
      },
    ])
    mocks.isCmdIntentRetryable.mockImplementation(
      (intent: { commandId: string }) => intent.commandId === 'cmd-retry',
    )
    mocks.retryDashboardIntent.mockResolvedValue({ result: {} })

    render(<PendingSaveNotice />)

    expect(await screen.findByText('Review 1 unconfirmed saves')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }))
    await waitFor(() => expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(1))
    expect(mocks.retryDashboardIntent).toHaveBeenCalledWith('user:alice', 'cmd-retry', {
      signal: expect.any(AbortSignal),
    })
  })

  it('renders nothing when the account has no pending dashboard command', async () => {
    mocks.findDashboardIntents.mockResolvedValue([])

    const { container } = render(<PendingSaveNotice />)

    await waitFor(() =>
      expect(mocks.findDashboardIntents).toHaveBeenCalledWith('user:alice', 'acme'),
    )
    expect(container).toBeEmptyDOMElement()
  })

  it('rescans when the tab regains focus, so an idle tab cannot miss a new entry', async () => {
    mocks.findDashboardIntents.mockResolvedValue([])

    render(<PendingSaveNotice />)

    await waitFor(() => expect(mocks.findDashboardIntents).toHaveBeenCalledTimes(1))
    window.dispatchEvent(new Event('focus'))
    await waitFor(() => expect(mocks.findDashboardIntents).toHaveBeenCalledTimes(2))
  })

  it('does not send a theme selection after the custom-palette save fails', async () => {
    mocks.findDashboardIntents.mockResolvedValue([
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-select',
        operation: 'dashboard.select_theme_preset',
        createdAt: 200,
      },
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-save',
        operation: 'dashboard.save_custom_theme_preset',
        createdAt: 100,
      },
    ])
    mocks.retryDashboardIntent.mockResolvedValue({ result: {} })
    mocks.retryDashboardIntent.mockRejectedValueOnce(new Error('offline'))

    render(<PendingSaveNotice />)
    fireEvent.click(await screen.findByRole('button', { name: 'Retry' }))

    await waitFor(() => expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(1))
    expect(mocks.retryDashboardIntent).toHaveBeenCalledWith('user:alice', 'cmd-save', {
      signal: expect.any(AbortSignal),
    })
  })

  it('sends the theme selection on a later retry once the palette save is confirmed', async () => {
    mocks.findDashboardIntents.mockResolvedValue([
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-select',
        operation: 'dashboard.select_theme_preset',
        createdAt: 200,
      },
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-save',
        operation: 'dashboard.save_custom_theme_preset',
        createdAt: 100,
      },
    ])
    mocks.retryDashboardIntent.mockResolvedValue({ result: {} })
    mocks.retryDashboardIntent.mockRejectedValueOnce(new Error('offline'))

    render(<PendingSaveNotice />)
    const retry = await screen.findByRole('button', { name: 'Retry' })

    fireEvent.click(retry)
    await waitFor(() => expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(1))

    fireEvent.click(retry)
    await waitFor(() => expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(3))
    expect(mocks.retryDashboardIntent).toHaveBeenNthCalledWith(2, 'user:alice', 'cmd-save', {
      signal: expect.any(AbortSignal),
    })
    expect(mocks.retryDashboardIntent).toHaveBeenNthCalledWith(3, 'user:alice', 'cmd-select', {
      signal: expect.any(AbortSignal),
    })
  })

  it('does not report a sibling tab holding the lease as a retry failure', async () => {
    mocks.findDashboardIntents.mockResolvedValue([
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-1',
        operation: 'dashboard.update_section',
        createdAt: 100,
      },
    ])
    mocks.retryDashboardIntent.mockRejectedValue(
      Object.assign(new Error('cmdIntent: command_resolution_pending'), {
        code: 'command_resolution_pending',
        details: { commandId: 'cmd-1', outcome: 'lease_held' },
      }),
    )

    render(<PendingSaveNotice />)
    fireEvent.click(await screen.findByRole('button', { name: 'Retry' }))

    await waitFor(() => expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(1))
    expect(toast).not.toHaveBeenCalled()
  })

  it('tells the user when a retried record was already resolved elsewhere', async () => {
    mocks.findDashboardIntents.mockResolvedValue([
      {
        accountScope: 'user:alice',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        commandId: 'cmd-1',
        operation: 'dashboard.update_section',
        createdAt: 100,
      },
    ])
    mocks.retryDashboardIntent.mockResolvedValue(null)

    render(<PendingSaveNotice />)
    fireEvent.click(await screen.findByRole('button', { name: 'Retry' }))

    await waitFor(() => expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(1))
    expect(toast).toHaveBeenCalledWith('Some saves were already resolved; the list was refreshed.')
  })
  it('abandons the old batch when A switches to B and back to A', async () => {
    mocks.accountScope = 'user:alice'
    mocks.retryDashboardIntent.mockClear()
    mocks.isCmdIntentRetryable.mockReturnValue(true)
    mocks.findDashboardIntents.mockImplementation(async (scope) =>
      scope === 'user:alice'
        ? ['first', 'second'].map((commandId, createdAt) => ({
            accountScope: scope,
            target: { community: 'acme' },
            targetKey: 'community:acme',
            commandId,
            createdAt,
            operation: 'dashboard.update_section',
          }))
        : [],
    )
    let finish: (result: unknown) => void = () => {}
    mocks.retryDashboardIntent.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finish = resolve
        }),
    )
    const { rerender } = render(<PendingSaveNotice />)
    fireEvent.click(await screen.findByRole('button', { name: 'Retry' }))
    const signal = mocks.retryDashboardIntent.mock.calls[0][2].signal
    mocks.accountScope = 'user:bob'
    rerender(<PendingSaveNotice />)
    expect(signal.aborted).toBe(true)
    mocks.accountScope = 'user:alice'
    rerender(<PendingSaveNotice />)
    await act(async () => finish({ result: {} }))
    expect(mocks.retryDashboardIntent).toHaveBeenCalledTimes(1)
  })
})
