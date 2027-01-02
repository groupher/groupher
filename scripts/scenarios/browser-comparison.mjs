import { spawn } from 'node:child_process'
import {
  appendFileSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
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
    hostCpuPressure: read('/proc/pressure/cpu'),
    hostCpuTicks: read('/proc/stat')?.split('\n')[0] ?? null,
    hostLoad: read('/proc/loadavg')?.split(' ').slice(0, 3) ?? null,
  }
}

const counters = (value) =>
  Object.fromEntries(
    (value ?? '').split('\n').flatMap((line) => {
      const [key, number] = line.trim().split(/\s+/)
      return key && /^\d+$/.test(number) ? [[key, Number(number)]] : []
    }),
  )

// 只聚合固定进程类别，不读取 cmdline、environ 或服务参数。
let priorProcesses = new Map()

function processGroups() {
  const currentProcesses = new Map()
  const groups = {}
  for (const pid of readdirSync('/proc').filter((name) => /^\d+$/.test(name))) {
    const value = read(`/proc/${pid}/stat`)
    if (!value) continue
    const closing = value.lastIndexOf(')')
    const name = value.slice(value.indexOf('(') + 1, closing)
    const category = /^(chrome|chromium)/.test(name)
      ? 'chromium'
      : /^(beam|erl_child)/.test(name)
        ? 'beam'
        : /^(node|bun|workerd|postgres)$/.test(name)
          ? name
          : null
    if (!category) continue
    const fields = value.slice(closing + 2).split(/\s+/)
    const identity = `${pid}:${fields[19]}`
    const cpuTicks = Number(fields[11]) + Number(fields[12])
    currentProcesses.set(identity, cpuTicks)
    const group = (groups[category] ??= { count: 0, rssBytes: 0, cpuTicksDelta: 0 })
    const priorTicks = priorProcesses.get(identity)
    if (priorTicks !== undefined) group.cpuTicksDelta += Math.max(0, cpuTicks - priorTicks)
    group.count += 1
    // VmRSS 使用内核提供的 kB，避免假设系统页大小。
    const rss = read(`/proc/${pid}/status`)?.match(/^VmRSS:\s+(\d+) kB$/m)
    group.rssBytes += Number(rss?.[1] ?? 0) * 1024
  }
  priorProcesses = currentProcesses
  return groups
}

async function runMeasured(command, args) {
  const samples = []
  const sample = () => {
    try {
      samples.push({ ...snapshot(), processes: processGroups() })
    } catch {
      samples.push({ timestampMs: Date.now(), unavailable: true })
    }
  }
  sample()
  const timer = setInterval(sample, 5_000)
  const child = spawn(command, args, { stdio: 'inherit', env: process.env })
  const forward = (signal) => child.kill(signal)
  const interrupt = () => forward('SIGINT')
  const terminate = () => forward('SIGTERM')
  process.on('SIGINT', interrupt)
  process.on('SIGTERM', terminate)
  const outcome = await new Promise((resolve) => {
    child.once('error', (error) => {
      console.error(error.message)
      resolve({ code: 1, signal: null })
    })
    child.once('exit', (code, signal) => resolve({ code, signal }))
  })
  clearInterval(timer)
  process.off('SIGINT', interrupt)
  process.off('SIGTERM', terminate)
  sample()
  try {
    mkdirSync('full-e2e', { recursive: true })
    writeFileSync(
      'full-e2e/browser-resources.json',
      JSON.stringify(
        {
          version: 1,
          commit: process.env.SCENARIO_HEAD ?? null,
          workers: Number(process.env.SCENARIO_E2E_WORKERS),
          runnerImage: process.env.ImageOS ?? null,
          runnerImageVersion: process.env.ImageVersion ?? null,
          intervalMs: 5_000,
          scope:
            'runner cgroup and host counters; RSS sums include shared pages; CPU deltas cover surviving sampled processes only; not peak unique memory',
          samples,
          outcome,
        },
        null,
        2,
      ),
    )
  } catch {
    console.warn('浏览器资源诊断不可用；保留原始执行结果')
  }
  if (process.env.BROWSER_COMPARISON === 'true' && process.env.GITHUB_STEP_SUMMARY) {
    try {
      const before = samples[0]
      const after = samples.at(-1)
      const result = {
        commit: process.env.SCENARIO_HEAD ?? null,
        workers: Number(process.env.SCENARIO_E2E_WORKERS),
        runnerImage: process.env.ImageOS ?? null,
        runnerImageVersion: process.env.ImageVersion ?? null,
        browserCommandElapsedSeconds: (after.timestampMs - before.timestampMs) / 1000,
        before,
        after,
        counterDeltas: Object.fromEntries(
          ['cpu.stat', 'memory.events'].map((name) => {
            const first = counters(before.cgroup?.[name])
            return [
              name,
              Object.fromEntries(
                Object.entries(counters(after.cgroup?.[name]))
                  .filter(([key]) => key in first)
                  .map(([key, value]) => [key, value - first[key]]),
              ),
            ]
          }),
        ),
      }
      appendFileSync(
        process.env.GITHUB_STEP_SUMMARY,
        '\n### 浏览器手动对照资源诊断\n\n缺失指标记为 null；计数属于整个 runner cgroup，不能单独归因于浏览器。\n\n```json\n' +
          JSON.stringify(result, null, 2) +
          '\n```\n',
      )
    } catch {
      console.warn('浏览器资源摘要不可用；保留原始执行结果')
    }
  }
  process.exitCode = outcome.code ?? (outcome.signal === 'SIGINT' ? 130 : 143)
}

const [phase, separator, command, ...args] = process.argv.slice(2)
if (phase === 'run') {
  if (separator !== '--' || !command) throw Error('Expected run -- command [args]')
  await runMeasured(command, args)
} else {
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
}
