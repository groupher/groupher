import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { cp, mkdir, mkdtemp, rename, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { scenarioReports } from './scenario-reports.ts'

test('共享执行键只计一次，拒绝错版本和外部链接，不转发原始诊断', async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'hub-scenarios-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const directory = join(root, '.playwright/scenarios/run')
  const key = 'post.upvote.roundtrip'
  const target = join(directory, 'system', key)
  await mkdir(target, { recursive: true })
  const candidate = 'a'.repeat(40)
  const requirements = ['post.upvote', 'post.undo-upvote'].map((id) => ({ id, steps: ['read'] }))
  const payload = {
    version: 1,
    candidate,
    selected: {
      system: {
        [key]: { source: 'scenarios/system/post.ts', steps: ['read'], requirements },
      },
    },
  }
  const plan = createHash('sha256').update(JSON.stringify(payload)).digest('hex')
  const results = requirements.map(({ id }) => ({
    id,
    key,
    status: 'blocked',
    steps: [{ step: 'read', status: 'not_run' }],
  }))
  const report = {
    version: 1,
    run: 'local',
    job: 'system',
    workflow: 'local',
    artifact: createHash('sha256').update('[]').digest('hex'),
    plan,
    commit: candidate,
    shard: key,
    check: 'system',
    side: 'candidate',
    durationMs: 10,
    status: 1,
    attempt: '1',
    samples: [],
    blocked: true,
    reason: 'private-token',
  }
  const file = join(target, 'report.json')
  await writeFile(join(directory, 'plan.json'), JSON.stringify({ ...payload, id: plan }))
  await writeFile(
    join(directory, 'summary.json'),
    JSON.stringify({ plan, count: 1, results, passed: false, errors: ['blocked'] }),
  )
  await writeFile(file, JSON.stringify(report))
  const history = await scenarioReports(root)
  assert.equal(history.runs[0].shards.length, 1)
  assert.equal(history.runs[0].shards[0].status, 'blocked')
  assert.equal(history.runs[0].cases.length, 2)
  assert.equal(JSON.stringify(history).includes('private-token'), false)
  const passed = { ...report, blocked: false, status: 0 }
  const steps = [{ step: 'read', status: 'passed' }]
  await writeFile(
    join(directory, 'summary.json'),
    JSON.stringify({
      plan,
      count: 1,
      passed: true,
      errors: [],
      results: results.map((item) => ({ ...item, status: 'passed', steps })),
    }),
  )
  await writeFile(file, JSON.stringify(passed))
  assert.deepEqual(await scenarioReports(root), { runs: [], unavailable: 1 })
  const samples = [{ key, status: 'passed', steps }]
  const complete = {
    ...passed,
    samples,
    artifact: createHash('sha256').update(JSON.stringify(samples)).digest('hex'),
  }
  await writeFile(file, JSON.stringify(complete))
  assert.equal((await scenarioReports(root)).runs[0].passed, true)
  const runs = join(root, '.playwright/scenarios/runs')
  const name = plan.slice(0, 12) + '-1798283602000'
  await mkdir(runs)
  await cp(directory, join(runs, name), { recursive: true })
  await cp(directory, join(runs, 'nested', name), { recursive: true })
  await symlink(directory, join(runs, 'linked'))
  const discovered = await scenarioReports(root)
  assert.deepEqual(discovered.runs.map((item) => item.directory).sort(), ['run', 'runs/' + name])
  assert.ok(discovered.runs.every((item) => item.passed))
  const outside = join(root, 'outside')
  await rename(runs, outside)
  await symlink(outside, runs)
  assert.deepEqual(
    (await scenarioReports(root)).runs.map((item) => item.directory),
    ['run'],
  )
  for (const change of [
    { attempt: [1] },
    { commit: 'b'.repeat(40) },
    { job: 'other' },
    { artifact: report.artifact },
    { samples: [{ key, status: 'passed', steps: [] }] },
    { samples: [{ key, status: 'failed', steps }] },
    { samples: [{ key, status: 'passed', steps: [...steps, ...steps] }] },
  ]) {
    await writeFile(file, JSON.stringify({ ...complete, ...change }))
    assert.deepEqual(await scenarioReports(root), { runs: [], unavailable: 1 })
  }
  await rm(file)
  await writeFile(join(root, 'external.json'), JSON.stringify(complete))
  await symlink(join(root, 'external.json'), file)
  assert.deepEqual(await scenarioReports(root), { runs: [], unavailable: 1 })
})
