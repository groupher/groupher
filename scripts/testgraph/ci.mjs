import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { digest } from '../verification/plan.mjs'
import { planFull } from '../verification/testgraph.mjs'
import { priorities } from './archive.mjs'
import { collect, runMix } from './daily.mjs'

// CI 只在原生门禁结束后影子发现本分片，不能把发现清单当成执行收据。
/** 冻结 CI 分片的原生发现身份和反馈顺序；影子清单不证明实际执行覆盖。 */
export function shadow(
  rows,
  changed,
  {
    GITHUB_SHA: sha,
    GITHUB_RUN_ID: run,
    GITHUB_RUN_ATTEMPT: attempt,
    MIX_TEST_PARTITION: partition,
    NATIVE_OUTCOME: outcome,
  },
) {
  if (
    !/^[a-f0-9]{40}$/.test(sha) ||
    !/^\d+$/.test(run) ||
    !/^\d+$/.test(attempt) ||
    !/^[1-8]$/.test(partition) ||
    !['success', 'failure'].includes(outcome)
  )
    throw new Error('invalid-ci-context')
  const files = [...new Set(rows.map((row) => row.file))]
  const priority = priorities({ tests: files }, rows, [], changed)
  const version = digest([sha, partition, 8, 'skip_ci'])
  const workspace = {
    workspaceId: 'ci-' + run + '-' + partition,
    baseCommit: sha,
    candidateCommit: sha,
    workspaceDigest: version,
  }
  const ci = {
    partition: Number(partition),
    native: { workflow: 'backend-tests', run, attempt: Number(attempt), job: 'test-' + partition },
  }
  const { plan } = planFull({
    workspace,
    ci,
    version,
    head: version,
    files,
    rows,
    priority,
    cache: 'ci',
  })
  return {
    run,
    attempt,
    partition,
    outcome,
    feedbackOnly: true,
    actualCoverage: 'unknown',
    planned: rows.length,
    priorityFiles: priority.length,
    plan,
  }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const dir = mkdtempSync(join(tmpdir(), 'testgraph-'))
  try {
    const api = process.cwd()
    const git = (...args) => execFileSync('git', args, { encoding: 'utf8' })
    if (git('rev-parse', 'HEAD').trim() !== process.env.GITHUB_SHA) throw new Error('ci-head-drift')
    const changed = git('diff', '--name-only', '-z', 'HEAD^', 'HEAD').split('\0')
    const path = join(dir, 'events')
    const exit = runMix({
      api,
      path,
      dry: true,
      files: [],
      args: ['--no-compile', '--partitions', '8', '--exclude', 'skip_ci', '--max-cases', '8'],
    })
    const receipt = shadow(collect(path, exit, true, api), changed, process.env)
    writeFileSync(join(process.env.RUNNER_TEMP, 'testgraph-shadow.json'), JSON.stringify(receipt), {
      flag: 'wx',
    })
    console.log(JSON.stringify({ ...receipt, plan: receipt.plan.planDigest }))
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}
