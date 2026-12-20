import { createHash } from 'node:crypto'
import fs from 'node:fs/promises'
import path from 'node:path'

import { describe, expect, it } from 'vitest'

import { createSourceWorkspace } from '../../../platforms/github/repo/workspace/sourceWorkspace'
import type { TSourceFile, TSourceWorkspace } from '../contracts'
import { isDocumentWithinRoot, loadDocuments, toDocumentTreeMetadata } from './documentFile'
import { analyzeFumadocs } from './frameworks/fumadocs'
import { analyzeSourceTree, analyzeSourceWorkspace, detectFramework } from './index'
import { parseStaticConfig } from './staticConfig'

const fixtureRoot = path.resolve(process.cwd(), 'test/fixtures/frameworks')

const loadFixture = async (fixture: string) => {
  const root = path.join(fixtureRoot, fixture)
  const files = new Map<string, string>()
  const visit = async (directory: string): Promise<void> => {
    for (const entry of await fs.readdir(directory, { withFileTypes: true })) {
      const filename = path.join(directory, entry.name)
      if (entry.isDirectory()) await visit(filename)
      else if (!filename.includes(`${path.sep}expected${path.sep}`)) {
        files.set(
          path.relative(root, filename).replaceAll(path.sep, '/'),
          await fs.readFile(filename, 'utf8'),
        )
      }
    }
  }
  await visit(root)
  return createSourceWorkspace('a'.repeat(40), files)
}

const fixtures = [
  ['docusaurus/basic', 'docusaurus'],
  ['fumadocs/basic', 'fumadocs'],
  ['mkdocs/basic', 'mkdocs'],
  ['nextra/basic', 'nextra'],
  ['rspress/basic', 'rspress'],
  ['starlight/basic', 'starlight'],
  ['vitepress/basic', 'vitepress'],
] as const

describe('Docs framework analyzer', () => {
  it.each(fixtures)('builds the same tree from pre-parsed documents for %s', async (fixture) => {
    const workspace = await loadFixture(fixture)
    const baseline = await analyzeSourceWorkspace(workspace)
    const documents = await loadDocuments(workspace, baseline.tree.source.root)
    const treeDocuments = new Map(
      Array.from(documents, ([sourcePath, document]) => [
        sourcePath,
        toDocumentTreeMetadata(document),
      ]),
    )

    await expect(analyzeSourceTree(workspace, treeDocuments)).resolves.toEqual(baseline.tree)
  })

  it.each(fixtures)('detects and analyzes %s', async (fixture, framework) => {
    const workspace = await loadFixture(fixture)

    expect(detectFramework(workspace)).toBe(framework)
    const analysis = await analyzeSourceWorkspace(workspace)
    expect(analysis.tree.source.framework).toBe(framework)
    expect(analysis.documents.length).toBeGreaterThan(0)
    expect(analysis.tree.navigation.length).toBeGreaterThan(0)
  })

  it.each(fixtures.map(([fixture]) => fixture))(
    'matches the canonical SourceTree fixture for %s',
    async (fixture) => {
      const workspace = await loadFixture(fixture)
      const expected = JSON.parse(
        await fs.readFile(path.join(fixtureRoot, fixture, 'expected/tree.json'), 'utf8'),
      ) as unknown

      await expect(analyzeSourceWorkspace(workspace)).resolves.toMatchObject({ tree: expected })
    },
  )

  it('reads each Markdown file once for navigation, provenance, byte size and raw content hash', async () => {
    const path = 'src/content/docs/index.md'
    const markdown = '---\ntitle: 文档首页\n---\n\nA guide.\n'
    const workspace = createSourceWorkspace(
      'a'.repeat(40),
      new Map([
        ['astro.config.mjs', "export default { integrations: [{ sidebar: [{ slug: '' }] }] }"],
        [path, markdown],
        ['src/content/docs/second.md', '---\nslug: /\n---\n# Same route'],
      ]),
    )
    const markdownReads: string[] = []
    const analysis = await analyzeSourceWorkspace({
      ...workspace,
      readText: (path) => {
        if (path.endsWith('.md')) markdownReads.push(path)
        return workspace.readText(path)
      },
    })

    expect(markdownReads).toEqual([path, 'src/content/docs/second.md'])
    expect(analysis.documents[0]).toMatchObject({
      title: '文档首页',
      sizeBytes: Buffer.byteLength(markdown),
      contentHash: `source-md-v1:${createHash('sha256').update(markdown).digest('hex')}`,
    })
    expect(analysis.tree.navigation[0]).toMatchObject({ pages: [{ sourcePath: path }] })
  })

  it('supports the VitePress additional-config static function pattern', async () => {
    const analysis = await analyzeSourceWorkspace(await loadFixture('vitepress/additional_config'))

    expect(analysis.tree.navigation).toHaveLength(2)
    expect(JSON.stringify(analysis.tree.navigation)).toContain('Getting Started')
  })

  it('uses the canonical repository root for root-level VitePress and worker document selection', async () => {
    const workspace = createSourceWorkspace(
      'c'.repeat(40),
      new Map([
        [
          '.vitepress/config.ts',
          "export default { themeConfig: { sidebar: [{ text: 'Guide', link: '/docs/guide' }] } }",
        ],
        ['docs/guide.md', '# Guide\n\nA real document.'],
        ['README.md', '# Project'],
        ['package.json', '{}'],
      ]),
    )

    const planned = await analyzeSourceTree(workspace, new Map())
    expect(planned.source.root).toBe('.')
    const workerFiles = workspace.files.filter((file) =>
      isDocumentWithinRoot(file.path, planned.source.root),
    )
    expect(workerFiles.map((file) => file.path).sort()).toEqual(['README.md', 'docs/guide.md'])

    const analysis = await analyzeSourceWorkspace(workspace)
    expect(analysis.tree.source.root).toBe('.')
    expect(analysis.documents).toHaveLength(2)
    expect(analysis.documents).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ sourceRef: 'docs/guide.md', route: '/docs/guide' }),
      ]),
    )
    const parsed = await loadDocuments(workspace, planned.source.root)
    const supplied = new Map(
      Array.from(parsed, ([sourcePath, document]) => [
        sourcePath,
        toDocumentTreeMetadata(document),
      ]),
    )
    await expect(analyzeSourceTree(workspace, supplied)).resolves.toEqual(analysis.tree)
    expect(isDocumentWithinRoot('../guide.md', '.')).toBe(false)
    expect(isDocumentWithinRoot('/guide.md', '.')).toBe(false)
    expect(isDocumentWithinRoot('docs/guide.md', 'docs')).toBe(true)
    expect(isDocumentWithinRoot('README.md', 'docs')).toBe(false)
  })

  it('supports the VitePress root sidebar array form', async () => {
    const workspace = createSourceWorkspace(
      'b'.repeat(40),
      new Map([
        [
          'docs/.vitepress/config.ts',
          `export default defineConfig({
            title: 'Example Docs',
            themeConfig: {
              sidebar: [
                {
                  text: 'Examples',
                  items: [{ text: 'Markdown Examples', link: '/markdown-examples' }],
                },
              ],
            },
          })`,
        ],
        ['docs/markdown-examples.md', '# Markdown Examples'],
        ['docs/index.md', '# Home'],
        ['docs/api/index.md', '---\ndraft: true\n---\n# API'],
      ]),
    )

    const analysis = await analyzeSourceWorkspace(workspace)

    expect(analysis.tree.navigation).toHaveLength(1)
    expect(analysis.tree.navigation[0]).toMatchObject({
      pages: [
        {
          pages: [{ route: '/markdown-examples', title: 'Markdown Examples', type: 'page' }],
          title: 'Examples',
          type: 'section',
        },
        {
          pages: [
            { navigationStatus: 'unlisted', route: '/', title: 'Home', type: 'page' },
            {
              draft: true,
              navigationStatus: 'unlisted',
              route: '/api',
              title: 'API',
              type: 'page',
            },
          ],
          title: 'Other pages',
          type: 'section',
        },
      ],
      routePrefix: '/',
      title: 'Example Docs',
      type: 'scope',
    })
    expect(JSON.stringify(analysis.tree.navigation).match(/"type":"page"/g)).toHaveLength(3)
    expect(JSON.stringify(analysis.tree.navigation)).toContain('"sizeBytes":')
  })

  it('indexes Fumadocs paths once and reads directory metadata with bounded concurrency', async () => {
    const sources = new Map([
      ['source.config.ts', "export default defineDocs({ dir: 'content/docs' })"],
      ['content/docs/meta.json', JSON.stringify({ pages: ['alpha', 'beta', 'gamma'] })],
      ['content/docs/alpha/meta.json', JSON.stringify({ pages: ['intro'], title: 'Alpha' })],
      ['content/docs/alpha/intro.md', '# Alpha intro'],
      ['content/docs/beta/meta.json', JSON.stringify({ pages: ['intro'], title: 'Beta' })],
      ['content/docs/beta/intro.md', '# Beta intro'],
      ['content/docs/gamma/meta.json', JSON.stringify({ pages: ['intro'], title: 'Gamma' })],
      ['content/docs/gamma/intro.md', '# Gamma intro'],
    ])
    const files = [...sources].map(([sourcePath, source]): TSourceFile => ({
      path: sourcePath,
      sizeBytes: Buffer.byteLength(source),
    }))
    files.some = () => {
      throw new Error('Fumadocs analyzer must not rescan workspace.files for each page')
    }

    let activeMetaReads = 0
    let maxMetaReads = 0
    const workspace: TSourceWorkspace = {
      files,
      readText: async (sourcePath) => {
        if (/content\/docs\/[^/]+\/meta\.json$/.test(sourcePath)) {
          activeMetaReads += 1
          maxMetaReads = Math.max(maxMetaReads, activeMetaReads)
          await new Promise((resolve) => setTimeout(resolve, 5))
          activeMetaReads -= 1
        }
        return sources.get(sourcePath)!
      },
      revision: 'c'.repeat(40),
    }

    const tree = await analyzeFumadocs(workspace)
    const [scope] = tree.navigation
    if (!scope || scope.type !== 'scope') throw new Error('Expected a Fumadocs scope.')

    expect(maxMetaReads).toBeGreaterThan(1)
    expect(scope.pages.map((item) => item.title)).toEqual(['Alpha', 'Beta', 'Gamma'])
  })

  it.each([
    ['nextra/app_router', 'nextra'],
    ['rspress/auto_navigation', 'rspress'],
  ] as const)('supports the %s framework variant', async (fixture, framework) => {
    const analysis = await analyzeSourceWorkspace(await loadFixture(fixture))

    expect(analysis.tree.source.framework).toBe(framework)
    expect(analysis.tree.navigation.length).toBeGreaterThan(0)
    expect(analysis.documents.length).toBeGreaterThan(0)
  })

  it('rejects executable dynamic config instead of importing repository code', () => {
    expect(() => parseStaticConfig('export default await loadConfig()', 'docs/config.ts')).toThrow(
      'statically readable',
    )
  })
})
