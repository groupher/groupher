import { lstat, readFile, readdir } from 'node:fs/promises'
import { join } from 'node:path'
import { createHash } from 'node:crypto'

const safeName = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,180}$/
const digest = (value: unknown) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const statuses = ['passed', 'failed', 'blocked', 'missing', 'not_run']

async function pathWithin(root: string, ...parts: string[]) {
  let path = root
  for (const part of parts) {
    if (part !== '.playwright' && !safeName.test(part)) throw new Error('Invalid report path')
    path = join(path, part)
    if ((await lstat(path)).isSymbolicLink()) throw new Error('Invalid report link')
  }
  return path
}

async function json(root: string, ...parts: string[]) {
  const file = await pathWithin(root, ...parts)
  const info = await lstat(file)
  if (!info.isFile() || info.size > 2_000_000) throw new Error('Invalid report file')
  return JSON.parse(await readFile(file, 'utf8'))
}

async function readRun(root: string, directory: string) {
  const plan = await json(root, directory, 'plan.json')
  const summary = await json(root, directory, 'summary.json')
  if (
    typeof plan.id !== 'string' ||
    plan.id !== summary.plan ||
    typeof plan.candidate !== 'string' ||
    !/^[a-f0-9]{40}$/.test(plan.candidate)
  )
    throw new Error('Report identity mismatch')
  const { id, ...payload } = plan
  if (plan.version !== 1 || digest(payload) !== id) throw new Error('Invalid plan')
  const tasks = plan.selected.system ?? {}
  const keys = Object.keys(tasks)
  if (
    summary.count !== keys.length ||
    keys.length > 100 ||
    !Array.isArray(summary.results) ||
    typeof summary.passed !== 'boolean' ||
    !Array.isArray(summary.errors)
  )
    throw new Error('Incomplete report')
  const results: {
    id: string
    key?: string
    status: string
    steps?: { step: string; status: string }[]
  }[] = summary.results
  const cases = results.map((item) => {
    const task = item.key && tasks[item.key]
    if (
      typeof item.id !== 'string' ||
      !safeName.test(item.id) ||
      (item.key !== undefined && (typeof item.key !== 'string' || !safeName.test(item.key))) ||
      !statuses.includes(item.status) ||
      (item.status !== 'missing' && (!task || !task.steps || !item.steps?.length))
    )
      throw new Error('Invalid scenario')
    const steps = (item.steps ?? []).map(({ step, status }) => {
      if (
        !task ||
        typeof step !== 'string' ||
        !safeName.test(step) ||
        !task.steps.includes(step) ||
        !statuses.includes(status)
      )
        throw new Error('Invalid step')
      return { step, status }
    })
    return { id: item.id, key: item.key, status: item.status, steps }
  })
  const gaps = cases.filter((item) => item.status === 'missing')
  if (
    gaps.length !== (plan.systemGaps ?? []).length ||
    gaps.some((item, index) => item.key !== undefined || item.id !== plan.systemGaps[index].id)
  )
    throw new Error('Missing coverage')
  const shards = await Promise.all(
    keys.map(async (key) => {
      const report = await json(root, directory, 'system', key, 'report.json')
      if (
        report.version !== 1 ||
        report.plan !== plan.id ||
        report.commit !== plan.candidate ||
        report.shard !== key ||
        report.check !== 'system' ||
        report.side !== 'candidate' ||
        !Number.isFinite(report.durationMs) ||
        report.durationMs < 0 ||
        !Number.isInteger(report.status) ||
        typeof report.attempt !== 'string' ||
        !/^\d{1,12}$/.test(report.attempt) ||
        !Array.isArray(report.samples) ||
        report.samples.length > 1 ||
        report.revision !== plan.revision ||
        report.artifact !== digest(report.samples) ||
        typeof report.run !== 'string' ||
        (report.run === 'local'
          ? report.job !== 'system' || report.workflow !== 'local'
          : !/^\d{1,24}$/.test(report.run) ||
            report.job !== 'scenarios' ||
            report.workflow !== 'Full-stack scenarios' ||
            plan.revision !== plan.candidate) ||
        (report.blocked !== undefined && typeof report.blocked !== 'boolean')
      )
        throw new Error('Shard identity mismatch')
      const owners = cases.filter((item: { key?: string }) => item.key === key)
      if (!owners.length || owners.length !== tasks[key].requirements.length)
        throw new Error('Missing owners')
      for (const [index, owner] of owners.entries()) {
        const requirement = tasks[key].requirements[index]
        if (
          owner.id !== requirement.id ||
          JSON.stringify(owner.steps.map((step: { step: string }) => step.step)) !==
            JSON.stringify(requirement.steps)
        )
          throw new Error('Wrong requirement')
      }
      const sample = report.samples[0]
      const steps = new Map<string, string>()
      const expectedSteps: string[] = tasks[key].steps
      if (
        !Array.isArray(expectedSteps) ||
        expectedSteps.some((name) => typeof name !== 'string' || !safeName.test(name))
      )
        throw new Error('Invalid expected steps')
      if (sample) {
        if (
          sample.key !== key ||
          (sample.status === 'passed' && sample.failure !== undefined) ||
          !Array.isArray(sample.steps) ||
          !['passed', 'failed'].includes(sample.status)
        )
          throw new Error('Invalid sample')
        for (const { step, status } of sample.steps) {
          if (
            !tasks[key].steps.includes(step) ||
            steps.has(step) ||
            !['passed', 'failed'].includes(status)
          )
            throw new Error('Invalid step evidence')
          steps.set(step, status)
        }
      }
      if (report.blocked && (sample || report.status === 0))
        throw new Error('Invalid blocked shard')
      for (const owner of owners) {
        if (owner.steps.some((step) => step.status !== (steps.get(step.step) ?? 'not_run')))
          throw new Error('Summary disagrees with sample')
        const expected = report.blocked
          ? 'blocked'
          : owner.steps.some((step) => step.status === 'failed')
            ? 'failed'
            : owner.steps.every((step) => step.status === 'passed')
              ? 'passed'
              : 'not_run'
        if (owner.status !== expected) throw new Error('Invalid result status')
      }
      const complete =
        sample?.status === 'passed' &&
        tasks[key].steps.every((step: string) => steps.get(step) === 'passed')
      const managed =
        !tasks[key].environment ||
        (report.environment === tasks[key].environment &&
          report.cleanup === 'cleaned' &&
          typeof report.instanceId === 'string' &&
          report.instanceId.length > 0 &&
          typeof report.seedRun === 'string' &&
          /^sys-[a-f0-9]{24}$/.test(report.seedRun))
      const status = report.blocked
        ? 'blocked'
        : report.status === 0 &&
            complete &&
            managed &&
            owners.every((item: { status: string }) => item.status === 'passed')
          ? 'passed'
          : 'failed'
      const source = tasks[key].source
      if (
        typeof source !== 'string' ||
        !source.split('/').every((part: string) => safeName.test(part))
      )
        throw new Error('Invalid source')
      return {
        key,
        status,
        durationMs: report.durationMs,
        source,
        environment: ['local', 'github'].includes(report.environment)
          ? report.environment
          : undefined,
        attempt: report.attempt,
        run: report.run,
        steps: expectedSteps.map((name) => ({
          name,
          status: steps.get(name) ?? 'not_run',
        })),
        stage: ['environment', 'supervisor', 'cleanup'].includes(report.stage)
          ? report.stage
          : undefined,
      }
    }),
  )
  if (shards.some((item) => item.run !== shards[0].run || item.attempt !== shards[0].attempt))
    throw new Error('Mixed attempts')
  const passed =
    cases.length > 0 &&
    cases.every((item) => item.status === 'passed') &&
    shards.every((item) => item.status === 'passed')
  if (summary.passed !== passed || (passed && summary.errors.length))
    throw new Error('Inconsistent summary')
  return {
    directory,
    commit: plan.candidate,
    plan: plan.id,
    cases,
    shards,
    passed,
  }
}

/** Inspect direct imports and one level of runner outputs, never arbitrary descendants. */
export async function scenarioReports(checkout: string) {
  const root = await pathWithin(checkout, '.playwright', 'scenarios').catch(() => null)
  if (!root) return { runs: [], unavailable: 0 }
  const runs = []
  let unavailable = 0
  for (const prefix of ['', 'runs']) {
    const parent = prefix ? await pathWithin(root, prefix).catch(() => null) : root
    if (!parent) continue
    const entries = await readdir(parent, { withFileTypes: true })
    for (const entry of entries) {
      if (!entry.isDirectory() || !safeName.test(entry.name)) continue
      const plan = await lstat(join(parent, entry.name, 'plan.json')).catch(() => null)
      if (!plan) continue
      try {
        const run = await readRun(parent, entry.name)
        runs.push({ ...run, directory: join(prefix, entry.name), updated: plan.mtimeMs })
      } catch {
        unavailable++
      }
    }
  }
  return { runs: runs.sort((a, b) => b.updated - a.updated), unavailable }
}
