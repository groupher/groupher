import { afterEach, expect, it } from 'vitest'

import { decodeJob, githubSource, isActiveJob, pendingCommand } from './job'

afterEach(() => sessionStorage.clear())

it('normalizes the public repository and preserves branch and root case', () => {
  expect(githubSource('https://github.com/Acme/Docs.git', 'Release', 'Docs/EN')).toEqual({
    platform: 'github',
    repo: 'acme/docs',
    branch: 'Release',
    contentRoot: 'Docs/EN',
  })
  expect(githubSource('https://me:token@github.com/a/b', 'main', '.')).toBeNull()
  expect(githubSource('https://github.com/a/b', 'main', '../private')).toBeNull()
})

it('recovers a lost command only within the same actor, community and intent', () => {
  const source = githubSource('https://github.com/acme/docs', 'main', '.')!
  const first = pendingCommand('alice', 'home', source, () => 'one')
  expect(pendingCommand('alice', 'home', source, () => 'two').commandId).toBe('one')
  expect(pendingCommand('bob', 'home', source, () => 'two').commandId).toBe('two')
  expect(pendingCommand('alice', 'other', source, () => 'two').commandId).toBe('two')
  expect(pendingCommand('alice', 'home', { jobId: 'job' }, () => 'two').commandId).toBe('two')
  first.clear()
  expect(pendingCommand('alice', 'home', source, () => 'three').commandId).toBe('three')
})

it('polls only active server phases', () => {
  expect(['analyzing', 'processing', 'applying'].every(isActiveJob)).toBe(true)
  expect(['reviewing', 'failed', 'cancelled', 'expired', 'completed'].some(isActiveJob)).toBe(false)
})

it('accepts exactly one target binding and rejects malformed projections', () => {
  const job = {
    jobId: 'job',
    status: 'reviewing',
    planRevision: 1,
    expiresAt: '2026-12-29T12:00:00Z',
    actions: ['selectTargets'],
    retryable: false,
    progress: {},
    sourceCollections: [
      { sourceCollectionKey: 'cloud', title: 'Cloud', slug: 'cloud' },
      { sourceCollectionKey: 'desktop', title: 'Desktop', slug: 'desktop' },
    ],
    plan: null,
    targets: [
      { targetKey: 'cloud', sourceCollectionKeys: ['cloud'], existingCollectionId: 'id' },
      {
        targetKey: 'desktop',
        sourceCollectionKeys: ['desktop'],
        newCollectionSpec: { name: 'Desktop', slug: 'desktop', requestKey: 'key' },
      },
    ],
  }
  expect(decodeJob(job)).toEqual(job)
  const plan = {
    units: [
      {
        unitId: 'both',
        targetKeys: ['cloud', 'desktop'],
        dependencies: [
          { fromTargetKey: 'cloud', toTargetKey: 'desktop', key: 'intro', ['kind']: 'link' },
        ],
      },
    ],
    operations: [
      {
        targetKey: 'cloud',
        sourceCollectionKey: 'cloud',
        nodeKey: 'intro',
        contentKey: 'cloud-intro',
        operation: 'skip',
        decision: 'skip',
        pinSkipped: true,
        shared: true,
        comparison: {
          body: { base: 'a'.repeat(64), source: 'b'.repeat(64), local: 'a'.repeat(64) },
          navigation: { base: null, source: 'c'.repeat(64), local: null },
          assets: { base: { a: 'a'.repeat(64) }, source: { a: 'a'.repeat(64) }, local: null },
        },
      },
    ],
    decisions: [],
    conflicts: [
      {
        resolution: 'fixSource',
        code: 'unsupported_image',
        message: 'secret',
        dimension: 'private',
        path: 'content/a.json',
      },
    ],
  }
  const navigation = {
    targetKey: 'cloud',
    sourceCollectionKey: 'cloud',
    nodeKey: 'group',
    action: 'keepLocal',
  }
  expect(decodeJob({ ...job, plan: { ...plan, decisions: [navigation] } }).plan?.decisions).toEqual(
    [navigation],
  )
  expect(() =>
    decodeJob({
      ...job,
      plan: { ...plan, decisions: [{ ...navigation, contentKey: 'ambiguous' }] },
    }),
  ).toThrow('INVALID_IMPORT_DECISION')
  const decoded = decodeJob({ ...job, plan }).plan
  expect(decoded?.operations[0].shared).toBe(true)
  expect(decoded?.units[0].dependencies).toEqual([
    { fromTargetKey: 'cloud', toTargetKey: 'desktop', key: 'intro', dependencyType: 'link' },
  ])
  const comparison = decoded?.operations[0].comparison
  expect(comparison?.body.base).toBe(comparison?.body.local)
  expect(comparison?.body.source).not.toBe(comparison?.body.local)
  expect(comparison?.assets.base).toBe(comparison?.assets.source)
  expect(comparison?.assets.local).toBeNull()
  expect(decodeJob({ ...job, plan }).plan?.operations[0].pinSkipped).toBe(true)
  expect(decodeJob({ ...job, plan }).plan?.conflicts).toEqual([
    {
      targetKey: null,
      contentKey: null,
      resolution: 'fixSource',
      code: 'unsupported_image',
      path: 'content/a.json',
    },
  ])
  expect(() => decodeJob({ ...job, targets: [{ targetKey: 'none' }] })).toThrow()
  expect(() => decodeJob({ ...job, progress: null })).toThrow()
})
