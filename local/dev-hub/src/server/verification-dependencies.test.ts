import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdir, mkdtemp, realpath, rm, symlink, truncate, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'

import { verificationDependencies } from './verification-dependencies.ts'

async function fixture(
  run: (root: string, dir: string, report: Record<string, unknown>) => Promise<void>,
) {
  const root = await mkdtemp(join(await realpath(tmpdir()), 'dependencies-'))
  const dir = join(root, '.playwright', 'verification-dependencies')
  const checkout = createHash('sha256').update(join(root, 'backend/api')).digest('hex')
  const report = {
    ...JSON.parse('{"version":1,"kind":"estimate"}'),
    target: null,
    snapshot: {
      checkout,
      otp: '29',
      elixir: '1.20',
      filter: 'test',
      index_scope: 'Mix test',
      compile: { status: 'verified' },
      test: { status: 'unknown' },
    },
    estimate: {
      modules: 2,
      scc_members: [['A'], ['B']],
      edges: [],
      direct_file_rankings: { compile: [], export: [], runtime: [] },
      recompiled_file_ranking: [],
    },
  }
  try {
    await mkdir(dir, { recursive: true })
    await run(root, dir, report)
  } finally {
    await rm(root, { recursive: true, force: true })
  }
}

test('按模块对照依赖边，编译失效时隐藏估算', async () =>
  fixture(async (root, dir, report) => {
    const save = (name: string, value: unknown) =>
      writeFile(join(dir, name + '.json'), JSON.stringify(value))
    await save('a', report)
    const edge = { from: 'A', to: 'B', type: 'compile', file: 'lib/b.ex' }
    await save('b', { ...report, estimate: { ...(report.estimate as object), edges: [edge] } })
    await save('c', {
      ...report,
      snapshot: { ...(report.snapshot as object), compile: { status: 'unknown' } },
    })
    await save('d', {
      ...report,
      estimate: {
        ...(report.estimate as object),
        edges: [edge, { ...edge, file: 'lib/../private.ex' }],
      },
    })
    const { archives } = await verificationDependencies(root, {})
    const [partial, invalid, current, baseline] = archives
    const hidden = await verificationDependencies(root, { id: partial.id })
    assert.equal(hidden.detail?.hidden, 1)
    assert.deepEqual(hidden.detail?.edges, [edge])
    assert.equal((await verificationDependencies(root, { id: invalid.id })).detail, undefined)
    const { detail } = await verificationDependencies(root, {
      id: current.id,
      baseline: baseline.id,
      module: 'A',
    })
    assert.deepEqual(detail?.comparison?.edges.added, [edge])
    assert.equal(detail?.actual, null)
    assert.equal(
      (await verificationDependencies(root, { id: current.id, baseline: invalid.id })).detail
        ?.comparison,
      null,
    )
  }))

test('拒绝跨树、越界路径、链接及超限文件，隐藏未知字段', async () =>
  fixture(async (root, dir, report) => {
    const path = join(dir, 'ok.json')
    await writeFile(path, JSON.stringify({ ...report, secret: 'private-data' }))
    await writeFile(
      join(dir, 'foreign.json'),
      JSON.stringify({ ...report, snapshot: { checkout: 'else' } }),
    )
    await writeFile(
      join(dir, 'unsafe.json'),
      JSON.stringify({ ...report, target: '../../private-data' }),
    )
    await symlink(path, join(dir, 'link.json'))
    await writeFile(join(dir, 'large.json'), '')
    await truncate(join(dir, 'large.json'), 9 * 1024 * 1024)
    const data = await verificationDependencies(root, {})
    assert.deepEqual(data.unavailable, 4)
    assert.equal(data.archives.length, 1)
    assert.ok(!JSON.stringify(data).includes('private-data'))
    assert.equal((await verificationDependencies(root, { id: '../../ok.json' })).detail, undefined)
  }))
