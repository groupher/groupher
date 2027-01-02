import assert from 'node:assert/strict'
import { execFile, execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { pathToFileURL } from 'node:url'
import { parseArgs, promisify } from 'node:util'
import { testPath } from './archive.mjs'

const sha = /^[a-f0-9]{40}$/
const count = 8
const integer = (n) => Number.isSafeInteger(n) && n >= 0
const sum = (files, times) => files.reduce((total, file) => total + times.get(file), 0)

/** 只核对成功的原生执行文件。计时报告没有逐用例身份，不能替代原生发现或失败核销。 */
export function audit({ run, attempt, commit, inventory, reports }) {
  assert.match(commit, sha)
  assert(integer(run) && run > 0 && integer(attempt) && attempt > 0)
  assert(inventory.length >= count && inventory.every(testPath))
  assert.equal(new Set(inventory).size, inventory.length)
  assert.equal(reports.length, count)
  const expected = [...inventory].sort()
  const times = new Map()
  const partitions = new Set()
  const totals = { passed: 0, skipped: 0, excluded: 0 }
  const native = []
  for (const row of reports) {
    const { partition, files, suiteRunUs } = row
    assert.equal(row.commit, commit)
    assert.equal(row.run, String(run))
    assert.equal(row.attempt, String(attempt))
    assert(integer(partition) && partition >= 1 && partition <= count && !partitions.has(partition))
    partitions.add(partition)
    assert(integer(suiteRunUs) && suiteRunUs > 0)
    assert(files.length > 0)
    const paths = files.map(({ file }) => file)
    assert.deepEqual(
      paths.sort(),
      expected.filter((_, i) => i % count === partition - 1),
    )
    for (const row of files) {
      assert(integer(row.durationUs) && !times.has(row.file))
      assert(row.passed || row.durationUs === 0)
      for (const name of Object.keys(totals)) {
        assert(integer(row[name]))
        totals[name] += row[name]
      }
      assert(row.passed + row.skipped + row.excluded > 0)
      times.set(row.file, row.durationUs)
    }
    native.push({ partition, files: paths.length, suiteRunUs, cumulativeUs: sum(paths, times) })
  }
  return {
    run,
    attempt,
    commit,
    expected,
    times,
    totals,
    native: native.sort((a, b) => a.partition - b.partition),
  }
}

/** 使用独立历史排程；候选时长仅用于事后评估，不能参与调度。 */
export function review(history, current, changed) {
  assert.notEqual(history.run, current.run)
  assert.equal(history.inventoryDigest, current.inventoryDigest)
  assert.deepEqual(history.expected, current.expected)
  const shards = Array.from({ length: count }, (_, i) => ({
    partition: i + 1,
    files: [],
    historicalUs: 0,
  }))
  const ordered = [...history.expected].sort((a, b) => history.times.get(b) - history.times.get(a))
  for (const file of ordered) {
    const lightest = shards.reduce((a, b) =>
      b.historicalUs < a.historicalUs ||
      (b.historicalUs === a.historicalUs && b.files.length < a.files.length)
        ? b
        : a,
    )
    lightest.files.push(file)
    lightest.historicalUs += history.times.get(file)
  }
  assert(shards.every((s) => s.files.length))
  assert.deepEqual(shards.flatMap((s) => s.files).sort(), current.expected)
  const hints = current.expected.filter(
    (file) =>
      changed.includes(file) ||
      changed.includes(file.replace(/^test\//, 'lib/').replace(/_test\.exs$/, '.ex')),
  )
  const omitted = current.expected.filter((file) => !hints.includes(file))
  const replay = shards.map((s) => ({ ...s, cumulativeUs: sum(s.files, current.times) }))
  return {
    feedbackOnly: true,
    requiresFull: true,
    history: {
      run: history.run,
      attempt: history.attempt,
      commit: history.commit,
      base: history.base,
    },
    current: {
      run: current.run,
      attempt: current.attempt,
      commit: current.commit,
      base: current.base,
    },
    native: {
      files: current.expected.length,
      totals: current.totals,
      shards: current.native,
      inventoryDigest: current.inventoryDigest,
    },
    replay,
    peakCumulativeUs: {
      native: Math.max(...current.native.map((s) => s.cumulativeUs)),
      replay: Math.max(...replay.map((s) => s.cumulativeUs)),
    },
    selection: {
      changed,
      hints,
      hintedCumulativeUs: sum(hints, current.times),
      omittedCount: omitted.length,
      omittedCumulativeUs: sum(omitted, current.times),
      dependencyCoverage: 'unknown',
    },
  }
}

const request = promisify(execFile)
async function readRun(repo, id) {
  assert.match(id, /^\d+$/)
  const get = async (endpoint, binary = false) => {
    const { stdout } = await request(
      'gh',
      ['api', '--allow-escape-sequences', 'repos/' + repo + '/' + endpoint],
      {
        encoding: 'buffer',
        maxBuffer: 32 * 1024 * 1024,
        timeout: 60000,
      },
    )
    return binary ? stdout : JSON.parse(stdout)
  }
  const root = 'actions/runs/' + id
  const run = await get(root)
  assert.equal(run.id, Number(id))
  assert.equal(run.event, 'pull_request')
  assert.equal(run.path, '.github/workflows/backend-tests.yml')
  assert.equal(run.status, 'completed')
  assert.equal(run.conclusion, 'success')
  const attempt = run.run_attempt
  const [{ jobs }, { artifacts }] = await Promise.all([
    get(root + '/attempts/' + attempt + '/jobs'),
    get(root + '/artifacts'),
  ])
  const reports = await Promise.all(
    Array.from({ length: count }, async (_, i) => {
      const matchingJobs = jobs.filter((j) => j.name === 'Run tests (partition ' + (i + 1) + '/8)')
      assert.equal(matchingJobs.length, 1)
      const [job] = matchingJobs
      assert.equal(job.conclusion, 'success')
      for (const step of ['Run tests', 'Summarize file timings', 'Upload file timings'])
        assert.equal(job.steps.find((s) => s.name === step)?.conclusion, 'success')
      const matches = artifacts.filter(
        (a) => a.name === 'backend-timing-' + attempt + '-' + (i + 1),
      )
      assert.equal(matches.length, 1)
      const [artifact] = matches
      assert(!artifact.expired && artifact.size_in_bytes < 1024 * 1024)
      assert.equal(artifact.workflow_run.id, run.id)
      assert.equal(artifact.workflow_run.head_sha, run.head_sha)
      const bytes = await get('actions/artifacts/' + artifact.id + '/zip', true)
      assert.equal('sha256:' + createHash('sha256').update(bytes).digest('hex'), artifact.digest)
      // 只读取一个已验证的 JSON 项，不把 ZIP 路径写入工作树。
      const report = JSON.parse(
        execFileSync(
          'python3',
          [
            '-c',
            `
import io,sys,zipfile
z=zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read()))
assert z.namelist()==['backend-timing.json'] and z.infolist()[0].file_size < 4*1024*1024
sys.stdout.buffer.write(z.read('backend-timing.json'))
`,
          ],
          { input: bytes, maxBuffer: 4 * 1024 * 1024 },
        ),
      )
      assert.equal(report.partition, i + 1)
      return report
    }),
  )
  const commit = reports[0].commit
  assert.match(commit, sha)
  const revision = await get('git/commits/' + commit)
  assert.equal(revision.sha, commit)
  assert.equal(revision.parents.length, 2)
  assert.equal(revision.parents[1].sha, run.head_sha)
  const base = revision.parents[0].sha
  assert.match(base, sha)
  const parent = await get('git/commits/' + base)
  assert.equal(parent.sha, base)
  const tree = async (ref) => {
    assert.match(ref, sha)
    const result = await get('git/trees/' + ref + '?recursive=1')
    assert.equal(result.truncated, false)
    assert.equal(result.sha, ref)
    const files = new Map()
    for (const item of result.tree) {
      if (item.type === 'tree' || !item.path.startsWith('backend/api/')) continue
      assert(item.type === 'blob' && item.mode.startsWith('100'))
      assert.match(item.sha, sha)
      const relative = item.path.slice('backend/api/'.length)
      assert(!files.has(relative))
      files.set(relative, item.sha)
    }
    return files
  }
  const [before, after] = await Promise.all([tree(parent.tree.sha), tree(revision.tree.sha)])
  const changed = [...new Set([...before.keys(), ...after.keys()])]
    .filter((file) => before.get(file) !== after.get(file))
    .sort()
  const inventory = [...after.keys()].filter(testPath)
  const inputs = ['mix.exs', '.tool-versions', ...inventory]
    .sort()
    .map((file) => [file, after.get(file)])
  assert(inputs.every(([, hash]) => sha.test(hash)))
  const inventoryDigest = createHash('sha256').update(JSON.stringify(inputs)).digest('hex')
  return {
    ...audit({ run: run.id, attempt, commit, inventory, reports }),
    base,
    changed,
    inventoryDigest,
    startedAt: Date.parse(run.run_started_at),
    completedAt: Math.max(...jobs.map((job) => Date.parse(job.completed_at))),
    pr: run.pull_requests[0]?.number,
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { values } = parseArgs({
    options: {
      repo: { type: 'string' },
      history: { type: 'string' },
      run: { type: 'string' },
    },
  })
  assert.match(values.repo, /^[\w.-]+\/[\w.-]+$/)
  const history = await readRun(values.repo, values.history)
  const current = await readRun(values.repo, values.run)
  assert(history.pr && history.pr === current.pr)
  assert(history.completedAt < current.startedAt)
  console.log(JSON.stringify(review(history, current, current.changed), null, 2))
}
