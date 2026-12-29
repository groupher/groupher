import { GROUPHER_AUTH_SIGNED_IN_COOKIE } from '@groupher/contracts/auth'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'

import { dismissLoginRequest, getLoginRequest, requestLogin } from '~/auth/login-request'
import AccountStoreProvider from '~/stores/account/provider'

vi.mock('~/ui/AccountUnit/Panel', () => ({
  default: ({
    onClose,
    returnTo,
    show,
  }: {
    onClose: () => void
    returnTo?: string
    show: boolean
  }) =>
    show ? (
      <button type='button' onClick={onClose}>
        {returnTo || 'login'}
      </button>
    ) : null,
}))

import AuthLoginModal from '.'

describe('AuthLoginModal', () => {
  afterEach(() => {
    act(() => dismissLoginRequest())
    document.cookie = `${GROUPHER_AUTH_SIGNED_IN_COOKIE}=; Max-Age=0; Path=/`
    vi.unstubAllGlobals()
  })

  it('opens for imperative login requests and preserves returnTo', async () => {
    render(<AuthLoginModal />)

    expect(screen.queryByRole('button')).toBeNull()
    act(() => requestLogin({ returnTo: '/home/doc/editor' }))

    expect(await screen.findByRole('button', { name: '/home/doc/editor' })).toBeVisible()
  })

  it('closes through the shared request store', async () => {
    render(<AuthLoginModal />)
    act(() => requestLogin())

    fireEvent.click(await screen.findByRole('button', { name: 'login' }))

    expect(screen.queryByRole('button')).toBeNull()
  })

  it('closes a pending login outside the account provider when the session is confirmed', async () => {
    const response = Promise.withResolvers<Response>()
    const fetchSession = vi.fn().mockReturnValue(response.promise)
    vi.stubGlobal('fetch', fetchSession)
    document.cookie = `${GROUPHER_AUTH_SIGNED_IN_COOKIE}=1; Path=/`
    const client = new QueryClient()

    requestLogin()
    render(
      <QueryClientProvider client={client}>
        <AccountStoreProvider>{null}</AccountStoreProvider>
        <AuthLoginModal />
      </QueryClientProvider>,
    )

    expect(await screen.findByRole('button', { name: 'login' })).toBeVisible()
    expect(fetchSession).toHaveBeenCalledOnce()
    response.resolve(
      Response.json({ data: { sessionState: { isValid: true, user: { login: 'viewer' } } } }),
    )

    await waitFor(() => expect(screen.queryByRole('button', { name: 'login' })).toBeNull())
    expect(getLoginRequest()).toBeNull()
  })
})
