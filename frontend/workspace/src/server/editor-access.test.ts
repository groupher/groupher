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

  it('keeps independent reviewers out of the working tree', async () => {
    mocks.getAuthToken.mockReturnValue('token')
    mocks.checkWorkspaceAccess.mockResolvedValue({
      facts: {
        membership: { isLord: false, permissions: ['DOC_QUEUE_PREVIEW', 'DOC_QUEUE_APPROVE'] },
      },
    })
    await expect(
      loadDocEditorData({
        data: { community: 'home', collectionId: 'cloud', docId: 'private' },
      }),
    ).resolves.toEqual({ reviewOnly: true, accessDenied: false, activeDocId: null })
    expect(mocks.fetchGraphQL).not.toHaveBeenCalled()
  })

  it('denies approval without preview before requesting any working tree data', async () => {
    mocks.getAuthToken.mockReturnValue('token')
    mocks.checkWorkspaceAccess.mockResolvedValue({
      facts: { membership: { isLord: false, permissions: ['DOC_QUEUE_APPROVE'] } },
    })
    await expect(
      loadDocEditorData({
        data: { community: 'home', collectionId: 'cloud', docId: 'private' },
      }),
    ).resolves.toEqual({ missingPreview: true, accessDenied: true, activeDocId: null })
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
