import { readFileSync } from 'node:fs'

import { expect, it } from 'vitest'

import { decodeNativePackage } from './contracts/nativePackage'
import { rebuildReferences } from './rebuildReferences'

const page = {
  sourceCollectionKey: 'cloud',
  nodeKey: 'intro',
  contentKey: 'cloud-intro',
  href: '/new/doc?collection=cloud&node=page-5',
}
const refs = { links: [page], assets: { diagram: 'asset_diagram' } }
const image = { type: 'img', assetKey: 'diagram', children: [{ text: '' }], id: 'image-1' }
const link = (target: unknown) => ({ type: 'a', target, children: [{ text: 'Link' }] })

it('rebuilds authorized references while preserving image position and the original body', () => {
  const body = [
    { type: 'p', children: [link({ sourceCollectionKey: 'cloud', nodeKey: 'intro' })] },
    image,
    { type: 'p', children: [link({ contentKey: 'cloud-intro' })] },
    image,
  ]
  const original = structuredClone(body)
  const result = rebuildReferences(body, refs)
  expect(body).toEqual(original)
  const rewritten = {
    type: 'img',
    assetPublicRef: 'asset_diagram',
    children: [{ text: '' }],
    id: 'image-1',
  }
  const paragraph = {
    type: 'p',
    children: [{ type: 'a', url: page.href, children: [{ text: 'Link' }] }],
  }
  expect(result).toEqual([paragraph, rewritten, paragraph, rewritten])
})

it('rejects partial, contradictory, missing and ambiguous targets', () => {
  for (const target of [
    { sourceCollectionKey: 'cloud', contentKey: 'cloud-intro' },
    { sourceCollectionKey: 'cloud', nodeKey: 'intro', contentKey: 'desktop-intro' },
    { contentKey: 'unknown' },
  ])
    expect(() => rebuildReferences([link(target)], refs)).toThrow()
  const ambiguous = { ...refs, links: [page, { ...page, sourceCollectionKey: 'desktop' }] }
  expect(() => rebuildReferences([link({ contentKey: page.contentKey })], ambiguous)).toThrow()
  expect(() =>
    rebuildReferences([link({ contentKey: page.contentKey })], {
      ...refs,
      links: [{ ...page, href: '//private.test/doc/5/start' }],
    }),
  ).toThrow()
})

it('rejects unbound images, nested images and invalid public references', () => {
  expect(() => rebuildReferences([image], { ...refs, assets: {} })).toThrow()
  expect(() => rebuildReferences([{ type: 'p', children: [image] }], refs)).toThrow()
  expect(() =>
    rebuildReferences([image], { ...refs, assets: { diagram: 'https://invalid.test' } }),
  ).toThrow()
})

it('keeps the authorized encoded node URL and anchor, rejecting malformed or unscoped destinations', () => {
  const input = { ...link({ contentKey: page.contentKey }), anchor: 'step-1' }
  const href = '/%E7%A4%BE%E5%8C%BA/doc?collection=cloud%20docs&node=page-5'
  expect(rebuildReferences([input], { ...refs, links: [{ ...page, href }] })).toEqual([
    { type: 'a', url: href + '#step-1', children: input.children },
  ])
  for (const invalid of [
    '/new/doc/5/start?collection=cloud',
    '/new/doc?collection=cloud',
    '/new/doc?collection=cloud&node=page-5&node=other',
    '/%2E%2E/doc?collection=cloud&node=page-5',
    '/new/doc?collection=cloud&node=%FF',
    '/new/doc?collection=cloud&node=page-5#wrong',
  ]) {
    expect(() =>
      rebuildReferences([input], { ...refs, links: [{ ...page, href: invalid }] }),
    ).toThrow()
  }
})

it('resolves the two independent intros and the shared setup in four B positions', () => {
  const read = (file: string) =>
    readFileSync(new URL('../../../../../../../docs/import/m3-0/a/B/' + file, import.meta.url))
  const manifest = JSON.parse(read('manifest.json').toString())
  const files = new Map([['manifest.json', read('manifest.json')]])
  for (const item of [...manifest.contents, ...manifest.assets])
    files.set(item.path, read(item.path))
  const pkg = decodeNativePackage(files)
  const links = ['desktop', 'cloud'].flatMap((sourceCollectionKey) =>
    ['intro', 'setup'].map((nodeKey) => ({
      sourceCollectionKey,
      nodeKey,
      contentKey: nodeKey === 'intro' ? sourceCollectionKey + '-intro' : 'setup',
      href:
        '/new/doc?collection=' +
        sourceCollectionKey +
        '&node=' +
        sourceCollectionKey +
        '-' +
        nodeKey,
    })),
  )
  expect(pkg.bodies.size).toBe(3)
  expect(pkg.manifest.collections[0].tabs[0].groups[0].pages[1]).toMatchObject({
    pages: [{ contentKey: 'setup' }],
  })
  expect(pkg.manifest.collections[1].tabs[0].groups[0].pages[1]).toMatchObject({
    contentKey: 'setup',
  })
  const references = { links, assets: { diagram: 'asset_setup' } }
  const rewrite = (sourceCollectionKey: string) =>
    rebuildReferences(pkg.bodies.get(sourceCollectionKey + '-intro'), {
      ...references,
      sourceCollectionKey,
    })
  expect(rewrite('desktop')[0]).toMatchObject({
    children: [{ text: '快速开始' }, { url: links[2].href }, { url: links[1].href }],
  })
  expect(rewrite('cloud')[0]).toMatchObject({
    children: [{ text: '快速开始' }, { url: links[0].href }],
  })
  expect(rebuildReferences(pkg.bodies.get('setup'), references)[1]).toMatchObject({
    assetPublicRef: 'asset_setup',
  })
  const shared = [link({ contentKey: 'setup' })]
  expect(
    rebuildReferences(shared, { ...references, sourceCollectionKey: 'cloud' })[0],
  ).toMatchObject({ url: links[3].href })
  expect(() => rebuildReferences(shared, references)).toThrow('ambiguous or missing target')
  expect(() => rebuildReferences(shared, { ...references, sourceCollectionKey: 'third' })).toThrow()
  expect(() =>
    rebuildReferences(shared, {
      ...references,
      sourceCollectionKey: 'desktop',
      links: [...links, links[1]],
    }),
  ).toThrow()
  expect(
    rebuildReferences(shared, {
      ...references,
      sourceCollectionKey: 'third',
      links: [links[3]],
    })[0],
  ).toMatchObject({ url: links[3].href })
  expect(() =>
    rebuildReferences(
      [link({ sourceCollectionKey: 'desktop', nodeKey: 'missing', contentKey: 'setup' })],
      {
        ...references,
        sourceCollectionKey: 'cloud',
        links: [links[3]],
      },
    ),
  ).toThrow()
})
