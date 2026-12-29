import { beforeEach, describe, expect, it, vi } from 'vitest'

import { loadWallpaperEditor } from './community'
import { loadDocEditorData } from './doc-editor'

const mocks = vi.hoisted(() => ({
  getAuthToken: vi.fn(),
  setPrivateCacheHeader: vi.fn(),
  fetchGraphQL: vi.fn(),
  checkWorkspaceAccess: vi.fn(),
}))

vi.mock('@tanstack/react-start', () => ({
  createServerFn: () => ({
    validator: () => ({ handler: (handler: unknown) => handler }),
  }),
}))
vi.mock('./graphql', () => mocks)
vi.mock('./workspace-access', () => ({ checkWorkspaceAccess: mocks.checkWorkspaceAccess }))

describe('direct editor Loader admission', () => {
  beforeEach(() => {
    vi.resetAllMocks()
  })

  it('does not request Wallpaper history without an authenticated session', async () => {
    mocks.getAuthToken.mockReturnValue(null)
    await expect(
      loadWallpaperEditor({ data: { community: 'home', accountScope: 'user:alice' } }),
    ).rejects.toThrow('TOKEN_MISSING')
    expect(mocks.fetchGraphQL).not.toHaveBeenCalled()
  })

  it('checks Docs page access before fetching the restricted tree', async () => {
    mocks.getAuthToken.mockReturnValue('token')
    mocks.checkWorkspaceAccess.mockRejectedValue(new Error('permission_denied'))
    await expect(loadDocEditorData({ data: { community: 'home', docId: null } })).rejects.toThrow(
      'permission_denied',
    )
    expect(mocks.checkWorkspaceAccess).toHaveBeenCalledWith({
      community: 'home',
      section: 'doc/editor',
    })
    expect(mocks.fetchGraphQL).not.toHaveBeenCalled()
  })
})
