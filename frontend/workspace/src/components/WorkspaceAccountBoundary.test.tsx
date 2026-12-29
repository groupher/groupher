import { render, screen } from '@testing-library/react'
import type { ReactNode } from 'react'
import { describe, expect, it, vi } from 'vitest'

import useAccount from '~/stores/account/hooks'

import WorkspaceAccountBoundary from './WorkspaceAccountBoundary'

vi.mock('~/stores/account/hooks')
vi.mock('./AuthRequired', () => ({ default: () => <div>sign-in</div> }))
vi.mock('./RoutePending', () => ({ default: () => <div>pending</div> }))

const mockedUseAccount = vi.mocked(useAccount)
const renderBoundary = (children: ReactNode = <div>dashboard</div>) =>
  render(<WorkspaceAccountBoundary>{children}</WorkspaceAccountBoundary>)

describe('WorkspaceAccountBoundary', () => {
  it('waits for AccountStore recovery', () => {
    mockedUseAccount.mockReturnValue({ loading: true, isLogin: false } as never)
    renderBoundary()
    expect(screen.getByText('pending')).toBeTruthy()
  })

  it('owns the anonymous sign-in state for all Workspace routes', () => {
    mockedUseAccount.mockReturnValue({ loading: false, isLogin: false } as never)
    renderBoundary()
    expect(screen.getByText('sign-in')).toBeTruthy()
  })

  it('holds old route content until the changed account has been admitted', () => {
    const revalidate = vi.fn()
    mockedUseAccount.mockReturnValue({
      loading: false,
      isLogin: true,
      accountScope: 'user:bob',
    } as never)
    const { rerender } = render(
      <WorkspaceAccountBoundary admittedAccountScope='user:alice' revalidate={revalidate}>
        <div>protected content</div>
      </WorkspaceAccountBoundary>,
    )
    expect(screen.queryByText('protected content')).toBeNull()
    expect(screen.getByText('pending')).toBeTruthy()
    expect(revalidate).toHaveBeenCalledOnce()
    rerender(
      <WorkspaceAccountBoundary admittedAccountScope='user:bob' revalidate={revalidate}>
        <div>protected content</div>
      </WorkspaceAccountBoundary>,
    )
    expect(screen.getByText('protected content')).toBeTruthy()
  })

  it('renders Workspace only for the resolved account', () => {
    mockedUseAccount.mockReturnValue({ loading: false, isLogin: true } as never)
    renderBoundary()
    expect(screen.getByText('dashboard')).toBeTruthy()
  })
})
