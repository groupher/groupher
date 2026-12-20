import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import {
  SOURCE_ANALYSIS_SCHEMA_VERSION,
  type TDocImportPreview,
  type TSourceAnalysis,
} from '../../threads/docs/contracts'
import {
  applyDocImport,
  cancelDocImport,
  previewDocImportTarget,
  startDocImport,
  stageDocImportBodies,
  stageDocImportRequestBytes,
  type TDocImportStageItem,
  type TSourceInfo,
} from './docsImport'

const tree = {
  navigation: [],
  schemaVersion: 2 as const,
  source: { configPaths: [], framework: 'vitepress', root: 'docs' },
}

const analysis: TSourceAnalysis = {
  badSmells: [],
  documents: [],
  schemaVersion: SOURCE_ANALYSIS_SCHEMA_VERSION,
  tree,
}

const sourceInfo: TSourceInfo = {
  branch: 'main',
  commit: 'abc123',
  configPaths: [],
  contentRoot: 'docs',
  framework: 'vitepress',
  repo: 'acme/docs',
  repoUrl: 'https://github.com/acme/docs',
}

describe('Docs import GraphQL Json variables', () => {
  beforeEach(() => {
    vi.stubEnv('SERVICE_AUTH_CLIENT_ID', 'import-test')
    vi.stubEnv('SERVICE_AUTH_CLIENT_SECRET', 'import-secret')
    vi.stubEnv('SERVICE_AUTH_TOKEN_ENDPOINT', 'https://auth.test/oauth2/token')
    vi.stubGlobal(
      'fetch',
      vi.fn(async () =>
        Response.json({ access_token: 'service-token', expires_in: 600, token_type: 'Bearer' }),
      ),
    )
  })

  afterEach(() => {
    vi.unstubAllEnvs()
    vi.unstubAllGlobals()
  })

  it.each([
    [4587, undefined],
    [4579, 'target_revision_conflict'],
    [4580, 'import_intent_conflict'],
  ])(
    'preserves the existing Worker classification for Phoenix error %s',
    async (code, reasonCode) => {
      const message = 'Import request rejected'
      const result = applyDocImport('home', 'job-1', {
        serviceSubject: 'service:import',
        graphqlEndpoint: 'https://example.test/graphql',
        fetchImpl: async () =>
          Response.json({ errors: [{ message, extensions: { code, reasonCode } }] }),
      })

      await expect(result).rejects.toMatchObject({ message, code: reasonCode })
    },
  )

  it('encodes the staged BodyBag thumbnail as a Json scalar and measures the actual request', async () => {
    const thumbnail = {
      version: 1 as const,
      blocks: [{ type: 'paragraph' as const, text: 'A "quoted" title.' }],
    }
    const items: TDocImportStageItem[] = [
      {
        externalRef: 'docs/guide.md',
        bodyBag: {
          bodyHash: 'hash',
          digest: 'A guide',
          html: '<p>A guide</p>',
          json: '[]',
          markdown: 'A guide',
          plainText: 'A guide',
          schemaVersion: 1,
          toc: [],
          thumbnail,
        },
      },
      { externalRef: 'docs/large.md', skipped: { code: 'content_too_large' } },
      {
        externalRef: 'docs/empty.md',
        failed: { code: 'empty_document', stage: 'conversion', message: 'Empty' },
      },
    ]
    let sent = ''
    await stageDocImportBodies('home', 'job-1', items, {
      serviceSubject: 'service:import',
      graphqlEndpoint: 'https://example.test/graphql',
      fetchImpl: async (_input, init) => {
        sent = String(init?.body)
        return Response.json({ data: { stageDocImportBodies: { status: 'READY' } } })
      },
    })
    const request = JSON.parse(sent)
    expect(request.variables.items[0].bodyBag.thumbnail).toBe(JSON.stringify(thumbnail))
    expect(request.variables.items.slice(1)).toEqual(items.slice(1))
    expect(stageDocImportRequestBytes('home', 'job-1', items)).toBe(Buffer.byteLength(sent, 'utf8'))
  })

  it('encodes SourceTree objects as the backend Json scalar string input', async () => {
    const requests: Array<Record<string, unknown>> = []
    const fetchImpl: typeof fetch = async (_input, init) => {
      requests.push({
        ...(JSON.parse(String(init?.body)) as Record<string, unknown>),
        headers: Object.fromEntries(new Headers(init?.headers).entries()),
      })
      const query = String((requests.at(-1) as { query?: unknown }).query)
      const data = query.includes('PreviewDocImportTarget')
        ? {
            previewDocImportTarget: {
              conflicts: [],
              counts: { assets: 0, groups: 0, links: 0, pages: 0, tabs: 0 },
              targetRevision: 'revision-1',
              targetTree: { tabs: [] },
            },
          }
        : query.includes('CancelDocImport')
          ? { cancelDocImport: { id: 'job-1', status: 'cancelled' } }
          : { startDocImport: { id: 'job-1', status: 'ready' } }
      return Response.json({ data })
    }

    const target = await previewDocImportTarget('home', sourceInfo, analysis, {
      fetchImpl,
      graphqlEndpoint: 'https://example.test/graphql',
      serviceSubject: 'service:import',
    })
    await startDocImport(
      'home',
      {
        badSmells: [],
        conflicts: target.conflicts,
        counts: target.counts,
        expiresAt: new Date().toISOString(),
        previewRef: 'prv_123456',
        schemaVersion: 1,
        sourceInfo,
        targetRevision: target.targetRevision,
        targetTree: target.targetTree,
        tree,
      } satisfies TDocImportPreview,
      {
        ...analysis,
        documents: ['a.md', 'b.md'].map((sourceRef) => ({
          contentHash: 'hash',
          route: '/',
          sizeBytes: 15,
          sourceRef,
          title: 'title',
          titleSource: 'filename',
        })),
      },
      'dset_123',
      {
        backendToken: 'backend-token',
        fetchImpl,
        graphqlEndpoint: 'https://example.test/graphql',
        serviceSubject: 'service:import',
      },
      new Set(['a.md']),
    )
    await cancelDocImport('home', 'job-1', {
      fetchImpl,
      graphqlEndpoint: 'https://example.test/graphql',
      serviceSubject: 'service:import',
    })

    expect(requests).toHaveLength(3)
    expect(requests[0]!.headers).toEqual({
      authorization: 'Bearer service-token',
      'content-type': 'application/json',
    })
    expect(requests[1]!.headers).toEqual({
      authorization: 'Bearer service-token',
      'content-type': 'application/json',
      'x-groupher-user-authorization': 'Bearer backend-token',
    })
    expect(requests[2]!.headers).toEqual({
      authorization: 'Bearer service-token',
      'content-type': 'application/json',
    })
    const previewVariables = requests[0]!.variables as Record<string, unknown>
    expect(typeof previewVariables.tree).toBe('string')
    expect(JSON.parse(previewVariables.tree as string)).toEqual(tree)

    const startVariables = requests[1]!.variables as Record<string, unknown>
    expect(startVariables.datasetRef).toBe('dset_123')
    expect(startVariables.documents).toMatchObject([
      { sourceRef: 'a.md', overwriteConfirmed: true },
      { sourceRef: 'b.md', overwriteConfirmed: false },
    ])
    expect(typeof startVariables.targetTree).toBe('string')

    expect(requests[2]!.variables).toEqual({ community: 'home', jobRef: 'job-1' })
  })
})
