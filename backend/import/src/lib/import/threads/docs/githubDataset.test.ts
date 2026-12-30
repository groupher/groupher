import { Files } from 'files-sdk'
import { memory } from 'files-sdk/memory'
import { expect, it } from 'vitest'

import FilesPreviewStore from '../../core/preview-store/filesPreviewStore'
import { createSourceWorkspace } from '../../platforms/github/repo/workspace/sourceWorkspace'
import { githubDataset } from './githubDataset'
import { publishSource } from './publisher'
import { rebuildReferences } from './rebuildReferences'

const instance = 'import-d4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c-analyze-1'
const source = {
  platform: 'github',
  repo: 'acme/docs',
  branch: 'main',
  contentRoot: 'pages',
} as const
const build = async (body: string) => {
  const workspace = createSourceWorkspace(
    'a'.repeat(40),
    new Map([
      ['pages/_meta.json', '{"start":"First","guide":"Next"}'],
      ['pages/start.mdx', body],
      ['pages/guide.mdx', '# Guide\n\n## Step\n\nText'],
      ['pages/ignored.mdx', '# Ignored'],
    ]),
  )
  const store = new FilesPreviewStore(new Files({ adapter: memory() }))
  const dataset = await githubDataset(store, instance, source, workspace)
  return { dataset, store }
}

it('keeps navigation order, excludes unlisted pages and records stable link coordinates', async () => {
  const { dataset, store } = await build('# Home\n\n[Guide](./guide.mdx#step)')
  expect(dataset.contents.map((item) => item.contentKey)).toEqual([
    'pages/start.mdx',
    'pages/guide.mdx',
  ])
  expect(dataset.contents[0].identity).toBe('unresolved')
  expect(dataset.contents[0].links).toEqual([
    {
      sourceCollectionKey: 'github',
      nodeKey: 'pages/guide.mdx',
      contentKey: 'pages/guide.mdx',
    },
  ])
  const body = await store.getBody(instance, dataset.contents[0].bodyRef)
  const target = {
    ...dataset.contents[0].links[0],
    sourceCollectionKey: 'github',
    nodeKey: 'pages/guide.mdx',
  }
  expect(JSON.stringify(body)).not.toContain('./guide.mdx#step')
  expect(
    JSON.stringify(
      rebuildReferences(body, {
        links: [{ ...target, href: '/home/doc?collection=main&node=guide' }],
        assets: {},
      }),
    ),
  ).toContain('/home/doc?collection=main&node=guide#step')
  expect(dataset.diagnostics).toContainEqual(
    expect.objectContaining({ code: 'excluded_source', sourceRef: 'pages/ignored.mdx' }),
  )
})

it('retains the image blocker even if the editor cannot convert the source', async () => {
  const { dataset, store } = await build('# Home\n\n![Diagram](./diagram.png)')
  expect(dataset.diagnostics).toContainEqual(
    expect.objectContaining({ code: 'unresolved_asset', level: 'error' }),
  )
  expect(await store.getBody(instance, dataset.contents[0].bodyRef)).toEqual({
    blocked: true,
    markdown: '# Home\n\n![Diagram](./diagram.png)',
  })
})

it('keeps a forward navigation anchor and the same authorized fragment in the published BodyBag', async () => {
  const workspace = createSourceWorkspace(
    'a'.repeat(40),
    new Map([
      ['mkdocs.yml', 'nav:\n  - Section: index.md#part%20one\n  - Home: index.md'],
      ['docs/index.md', '# Home\n\n## Section {#part%20one}\n\n[Self](#part%20one)'],
    ]),
  )
  const store = new FilesPreviewStore(new Files({ adapter: memory() }))
  const dataset = await githubDataset(
    store,
    instance,
    { ...source, contentRoot: 'docs' },
    workspace,
  )
  const target = {
    sourceCollectionKey: 'github',
    nodeKey: 'docs/index.md',
    contentKey: 'docs/index.md',
  }
  expect(dataset.collections[0].tabs[0].groups[0].pages).toMatchObject([
    { type: 'link', target, anchor: 'part%20one' },
    { type: 'page', contentKey: target.contentKey },
  ])
  expect(dataset.diagnostics).toEqual([])
  const body = await store.getBody(instance, dataset.contents[0].bodyRef)
  const href = '/home/doc?collection=docs&node=page-1'
  const published = await publishSource(
    target.contentKey,
    rebuildReferences(body, {
      links: [{ ...target, href }],
      assets: {},
    }),
  )
  expect(published).toHaveProperty('bodyBag')
  if ('bodyBag' in published) {
    expect(published.bodyBag.json).toContain(href + '#part%20one')
    expect(published.bodyBag.html).toContain('/home/doc?collection=docs&amp;node=page-1#part%20one')
  }
})

it('keeps conversion warnings on the source page without exposing unsupported attribute values', async () => {
  const { dataset } = await build('# Home\n\n<Tabs items={dynamicItems}>\n<Tab>Text</Tab>\n</Tabs>')
  expect(dataset.diagnostics).toContainEqual(
    expect.objectContaining({
      code: 'unsupported_attribute',
      level: 'warning',
      sourceRef: 'pages/start.mdx',
    }),
  )
  expect(JSON.stringify(dataset.diagnostics)).not.toContain('dynamicItems')
})

it('keeps the actual links inside Fumadocs notes and warnings', async () => {
  const store = new FilesPreviewStore(new Files({ adapter: memory() }))
  const workspace = createSourceWorkspace(
    'a'.repeat(40),
    new Map([
      ['content/docs/meta.json', '{"pages":["index","guide"]}'],
      [
        'content/docs/index.mdx',
        '# Start\n\n<Note>\n  [Guide](/guide)\n</Note>\n\n<Warning>\n  [Step](/guide#step)\n</Warning>\n\n<ParamField body="key" type="string">\n  [Guide](/guide)\n</ParamField>',
      ],
      ['content/docs/guide.mdx', '# Guide\n\n## Step'],
    ]),
  )
  const dataset = await githubDataset(
    store,
    instance,
    { ...source, contentRoot: 'content/docs' },
    workspace,
  )
  const page = dataset.contents[0]
  const body = await store.getBody(instance, page.bodyRef)
  expect(JSON.stringify(body)).toContain('"anchor":"step"')
  expect(JSON.stringify(body)).toContain('"target"')
  expect(dataset.diagnostics.filter((item) => item.level === 'error')).toEqual([])
})

it('resolves nested task links seen by the Starlight codec', async () => {
  const store = new FilesPreviewStore(new Files({ adapter: memory() }))
  const workspace = createSourceWorkspace(
    'a'.repeat(40),
    new Map([
      [
        'astro.config.mjs',
        'export default {integrations:[{sidebar:[{label:"Home",link:"/"},{label:"Guide",link:"/guide/"}]}]}',
      ],
      ['src/content/docs/index.md', '# Start\n\n- [ ] Review\n\n      - [ ] Read [Guide](/guide/)'],
      ['src/content/docs/guide.md', '# Guide'],
    ]),
  )
  const dataset = await githubDataset(
    store,
    instance,
    { ...source, contentRoot: 'src/content/docs' },
    workspace,
  )
  const page = dataset.contents[0]
  const body = await store.getBody(instance, page.bodyRef)
  expect(JSON.stringify(body)).not.toContain('"/guide/"')
  expect(page.links).toMatchObject([{ contentKey: 'src/content/docs/guide.md' }])
})
