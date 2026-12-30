import { afterEach, expect, it, vi } from 'vitest'

import { uploadArchive } from './archive'

const file = new File(['ZIP'], 'docs.zip')
const signal = new AbortController().signal
const source = {
  platform: 'archive',
  sourceKey: 'product manual',
  artifactRef: 'import/uploads/74e08da4-cb09-46f3-a18e-23a0fd569015.zip',
}
const expiresAt = new Date(Date.now() + 60_000).toISOString()
afterEach(() => vi.unstubAllGlobals())

it('sends the original ZIP and accepts only the server-authorized source', async () => {
  const fetcher = vi.fn().mockResolvedValue(Response.json({ source, expiresAt }))
  vi.stubGlobal('fetch', fetcher)
  expect(
    await uploadArchive('cm_0123456789abcdef0123456789abcdef', source.sourceKey, file, signal),
  ).toEqual(source)
  expect(fetcher).toHaveBeenCalledWith(
    '/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=product+manual',
    expect.objectContaining({
      method: 'POST',
      body: file,
      headers: { 'content-type': 'application/zip' },
      credentials: 'same-origin',
      cache: 'no-store',
    }),
  )
})

it('rejects mismatched or expired receipts and empty archives', async () => {
  const fetcher = vi
    .fn()
    .mockResolvedValueOnce(Response.json({ source, expiresAt }))
    .mockResolvedValueOnce(Response.json({ source, expiresAt: '2000-01-01T00:00:00Z' }))
  vi.stubGlobal('fetch', fetcher)
  await expect(
    uploadArchive('cm_0123456789abcdef0123456789abcdef', 'other', file, signal),
  ).rejects.toThrow()
  await expect(
    uploadArchive('cm_0123456789abcdef0123456789abcdef', source.sourceKey, file, signal),
  ).rejects.toThrow()
  await expect(
    uploadArchive(
      'cm_0123456789abcdef0123456789abcdef',
      source.sourceKey,
      new File([], 'empty.zip'),
      signal,
    ),
  ).rejects.toThrow()
  expect(fetcher).toHaveBeenCalledTimes(2)
})

it.each([undefined, '7', 'home', 'cm_invalid'])(
  'rejects invalid community ref %s before upload',
  async (ref) => {
    const fetcher = vi.fn()
    vi.stubGlobal('fetch', fetcher)
    await expect(uploadArchive(ref, source.sourceKey, file, signal)).rejects.toThrow()
    expect(fetcher).not.toHaveBeenCalled()
  },
)
