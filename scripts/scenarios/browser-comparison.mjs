import { appendFileSync, existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { availableParallelism, cpus } from 'node:os'
import { join } from 'node:path'

// 只记录资源白名单，不导出环境、进程参数或完整 /proc 信息。
const read = (path) => {
  try {
    return readFileSync(path, 'utf8').trim()
  } catch {
    return null
  }
}

function snapshot() {
  let cgroup = '/sys/fs/cgroup'
  const membership = (read('/proc/self/cgroup') ?? '')
    .split('\n')
    .find((line) => line.startsWith('0::'))
  if (membership) {
    const candidate = join(cgroup, membership.slice(3))
    if (existsSync(join(candidate, 'cpu.stat'))) cgroup = candidate
  }
  return {
    timestampMs: Date.now(),
    cpuCount: cpus().length,
    availableCpuCount: availableParallelism(),
    cgroup: Object.fromEntries(
      [
        'cpu.max',
        'cpu.stat',
        'cpuset.cpus.effective',
        'cpu.pressure',
        'memory.max',
        'memory.current',
        'memory.events',
        'memory.pressure',
      ].map((name) => [name, read(join(cgroup, name))]),
    ),
    hostMemoryPressure: read('/proc/pressure/memory'),
  }
}

const counters = (value) =>
  Object.fromEntries(
    (value ?? '').split('\n').flatMap((line) => {
      const [key, number] = line.trim().split(/\s+/)
      return key && /^\d+$/.test(number) ? [[key, Number(number)]] : []
    }),
  )

const [phase] = process.argv.slice(2)
if (!['before', 'after'].includes(phase)) throw Error('Expected before or after')
const destination = join(process.env.RUNNER_TEMP, 'browser-comparison.json')
const current = snapshot()
if (phase === 'before') {
  writeFileSync(destination, JSON.stringify(current))
} else {
  try {
    const before = JSON.parse(readFileSync(destination, 'utf8'))
    const counterDeltas = Object.fromEntries(
      ['cpu.stat', 'memory.events'].map((name) => {
        const first = counters(before.cgroup[name])
        return [
          name,
          Object.fromEntries(
            Object.entries(counters(current.cgroup[name]))
              .filter(([key]) => key in first)
              .map(([key, value]) => [key, value - first[key]]),
          ),
        ]
      }),
    )
    const result = {
      commit: process.env.SCENARIO_HEAD ?? null,
      workers: Number(process.env.SCENARIO_E2E_WORKERS),
      runnerImage: process.env.ImageOS ?? null,
      runnerImageVersion: process.env.ImageVersion ?? null,
      browserCommandElapsedSeconds: (current.timestampMs - before.timestampMs) / 1000,
      before,
      after: current,
      counterDeltas,
    }
    appendFileSync(
      process.env.GITHUB_STEP_SUMMARY,
      '\n### 浏览器手动对照资源诊断\n\n缺失指标记为 null；计数属于整个 runner cgroup，不能单独归因于浏览器。\n\n```json\n' +
        JSON.stringify(result, null, 2) +
        '\n```\n',
    )
  } finally {
    rmSync(destination, { force: true })
  }
}
