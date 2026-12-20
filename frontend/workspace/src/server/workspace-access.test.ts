import { beforeEach, describe, expect, it, vi } from 'vitest'

import { checkWorkspaceAccess } from './workspace-access'

const mocks = vi.hoisted(() => ({
  getAuthToken: vi.fn(),
  hasSignedInHint: vi.fn(),
  fetchGraphQL: vi.fn(),
  setPrivateCacheHeader: vi.fn(),
}))

vi.mock('./graphql', () => mocks)
vi.mock('@tanstack/react-start', () => ({
  createServerOnlyFn: (handler: unknown) => handler,
  createServerFn: () => ({
    validator: () => ({ handler: (handler: unknown) => handler }),
  }),
}))

describe('Workspace authorization recovery', () => {
  beforeEach(() => {
    vi.resetAllMocks()
  })

  it('requests existing-session recovery when only the access token is missing', async () => {
    mocks.getAuthToken.mockReturnValue(null)
    mocks.hasSignedInHint.mockReturnValue(true)
    await expect(checkWorkspaceAccess({ community: 'home', section: 'overview' })).rejects.toThrow(
      'TOKEN_MISSING',
    )
    expect(mocks.setPrivateCacheHeader).toHaveBeenCalledOnce()
    expect(mocks.fetchGraphQL).not.toHaveBeenCalled()
  })

  it('asks an anonymous viewer to sign in without an unnecessary refresh', async () => {
    mocks.getAuthToken.mockReturnValue(null)
    mocks.hasSignedInHint.mockReturnValue(false)
    await expect(checkWorkspaceAccess({ community: 'home', section: 'overview' })).rejects.toThrow(
      'SESSION_MISSING',
    )
  })
})
