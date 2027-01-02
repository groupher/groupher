import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { listOauthProviders } from '~/auth'
import { signIn } from '~/oauth'

import Panel from './Panel'

const pageLockMocks = vi.hoisted(() => ({
  lockPage: vi.fn(),
  unlockPage: vi.fn(),
}))

vi.mock('~/dom', () => pageLockMocks)
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('@groupher/icons/site/Close', () => ({ default: () => null }))
vi.mock('~/oauth', () => ({ signIn: vi.fn() }))
vi.mock('~/auth', () => ({ listOauthProviders: vi.fn() }))

beforeEach(() => {
  vi.mocked(listOauthProviders).mockResolvedValue([
    { provider: 'github', state: 'open' },
    { provider: 'linuxdo', state: 'existing' },
  ])
  vi.mocked(signIn).mockResolvedValue(undefined)
})

afterEach(() => {
  cleanup()
  vi.clearAllMocks()
})

describe('AccountUnit Panel', () => {
  it('exposes the sign-in dialog and unlocks the page on native cancel', () => {
    const onClose = vi.fn()
    render(<Panel show onClose={onClose} />)

    expect(screen.getByRole('dialog', { name: 'Sign in' })).toBeInTheDocument()
    expect(pageLockMocks.lockPage).toHaveBeenCalledOnce()
    expect(screen.getByRole('link', { name: 'login.bind.hint' })).toHaveAttribute('href', '/')
    expect(screen.getByRole('link', { name: 'need.help' })).toHaveAttribute('href', '/')
    fireEvent(
      screen.getByRole('dialog', { name: 'Sign in' }),
      new Event('cancel', { bubbles: false, cancelable: true }),
    )

    expect(onClose).toHaveBeenCalledOnce()
    expect(pageLockMocks.unlockPage).toHaveBeenCalledOnce()
  })

  it('starts the selected admitted provider', async () => {
    render(<Panel show onClose={vi.fn()} />)
    const linux = await screen.findByRole('button', { name: /Linux DO/ })
    expect(linux).toHaveTextContent('login.providers.existing')
    fireEvent.click(linux)
    await waitFor(() => expect(signIn).toHaveBeenCalledWith('linuxdo', { callbackUrl: undefined }))
  })
})
