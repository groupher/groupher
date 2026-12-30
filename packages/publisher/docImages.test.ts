import { createHash } from 'node:crypto'

import { describe, expect, it } from 'vitest'

import { publishArtiment } from './index'
import { sanitizeArtimentHtml } from './sanitize'

const image = {
  type: 'img',
  assetPublicRef: 'asset_diagram',
  children: [{ text: '' }],
  id: 'block-1',
}
const paragraph = (text: string) => ({ type: 'p', children: [{ text }] })

describe('Docs 图片发布', () => {
  it('在正文、HTML 和哈希中保留图片位置与重复引用', async () => {
    const value = [
      paragraph('before'),
      image,
      paragraph('after'),
      { ...structuredClone(image), id: 'block-2' },
    ]
    const result = await publishArtiment(value)
    expect(JSON.parse(result.json)).toEqual(value)
    expect(result.html.match(/<img /g)).toHaveLength(2)
    expect(result.html.indexOf('before')).toBeLessThan(result.html.indexOf('data-asset-public-ref'))
    expect(result.html.indexOf('after')).toBeGreaterThan(
      result.html.indexOf('data-asset-public-ref'),
    )
    expect(result.html).not.toContain('src=')
    expect(result.plainText).toContain('before')
    expect(result.markdown).toContain('asset:asset_diagram')
    expect(result.bodyHash).not.toBe(
      (
        await publishArtiment([
          image,
          paragraph('before'),
          paragraph('after'),
          structuredClone(image),
        ])
      ).bodyHash,
    )
    expect(result.bodyHash).toBe(
      (await publishArtiment(value.map((block) => ({ ...block, id: 'transient' })))).bodyHash,
    )
  })

  it('允许只有图片的正文', async () => {
    const result = await publishArtiment([image])
    expect(result.plainText).toBe('')
    const canonical = '[{"assetPublicRef":"asset_diagram","children":[{"text":""}],"type":"img"}]'
    expect(result.bodyHash).toBe(createHash('sha256').update(canonical).digest('hex'))
    expect(result.html).toContain('data-asset-public-ref="asset_diagram"')
    expect(JSON.parse(result.json)).toEqual([image])
  })

  it.each([
    { ...image, assetPublicRef: 'https://example.org' },
    { ...image, assetPublicRef: 'asset_a" onerror="x' },
    { ...image, assetKey: 'source-only' },
    { ...image, src: 'https://example.org' },
    { ...image, url: 'data:image/png;base64,abc' },
    { ...image, children: [{ text: 'ignored' }] },
    { ...image, children: [{ text: '', bold: true }] },
    { type: 'img', assetKey: 'diagram', children: [{ text: '' }] },
    { type: 'p', children: [image] },
  ])('明确拒绝不支持的图片输入 %#', async (block) => {
    await expect(publishArtiment([block])).rejects.toMatchObject({ code: 'invalid_value' })
  })

  it('HTML 白名单只保留资源标识和 alt，没有网络地址或事件处理器', () => {
    const html = sanitizeArtimentHtml(
      '<img src="https://example.org" onerror="x"><img data-asset-public-ref="asset_diagram" alt="" src="https://example.org" onerror="x"><img data-asset-public-ref="bad">',
    )
    expect(html).toBe('<img data-asset-public-ref="asset_diagram" alt="" />')
  })
})
