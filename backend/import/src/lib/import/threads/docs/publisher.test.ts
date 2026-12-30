import { beforeEach, describe, expect, it, vi } from 'vitest'

import { DocumentImporterError } from '../../../document-importer/error'
import { MAX_BODY_BAG_BYTES, normalizeSource, publishSource } from './publisher'

const mocks = vi.hoisted(() => ({
  deserializeMarkdown: vi.fn(),
  publishArtiment: vi.fn(),
}))

vi.mock('@groupher/publisher', () => ({
  ArtimentPublisherError: class ArtimentPublisherError extends Error {},
  publishArtiment: mocks.publishArtiment,
}))
vi.mock('../../../document-importer/markdown', () => ({
  deserializeMarkdown: mocks.deserializeMarkdown,
}))
const sourceRef = 'docs/a.md'
describe('selected Docs staging', () => {
  beforeEach(() => {
    vi.resetAllMocks()
    mocks.deserializeMarkdown.mockReturnValue([{ children: [{ text: 'Body' }], type: 'p' }])
    mocks.publishArtiment.mockResolvedValue({ document: [] })
  })

  it.each(['heading', 'metadata', 'filename'] as const)(
    'normalizes frontmatter and the leading heading for a %s title',
    async (titleSource) => {
      const heading = { children: [{ text: 'Title' }], type: 'h1' }
      const paragraph = { children: [{ text: 'Body' }], type: 'p' }
      mocks.deserializeMarkdown.mockReturnValueOnce([heading, paragraph])
      const value = normalizeSource(
        '---\ntitle: Frontmatter title\n---\n# Title\n\nBody',
        'vitepress',
        titleSource,
      )
      await publishSource(sourceRef, value)
      expect(mocks.deserializeMarkdown).toHaveBeenCalledWith('# Title\n\nBody', {
        source: 'vitepress',
      })
      expect(mocks.publishArtiment).toHaveBeenCalledWith(
        titleSource === 'heading' ? [paragraph] : [heading, paragraph],
      )
    },
  )

  it('rejects unsupported source before publishing', () => {
    mocks.deserializeMarkdown.mockImplementationOnce(() => {
      throw new DocumentImporterError('unsupported_markdown', 'unsupported')
    })
    expect(() => normalizeSource('Broken', 'groupher', 'heading')).toThrow('unsupported')
    expect(mocks.publishArtiment).not.toHaveBeenCalled()
  })

  it('skips oversized output with the fixed size code', async () => {
    mocks.publishArtiment.mockResolvedValueOnce({ data: 'x'.repeat(MAX_BODY_BAG_BYTES) })
    expect(await publishSource(sourceRef, [])).toEqual({
      externalRef: sourceRef,
      skipped: { code: 'content_too_large' },
    })
  })
})
