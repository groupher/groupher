import { localVerification } from './environment.mjs'
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  writeFileSync,
  rmSync,
  rmdirSync,
} from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { digest } from '../verification/plan.mjs'
import { planFull } from '../verification/testgraph.mjs'
import {
  available,
  collector,
  collectorVersion,
  relations,
  relevant,
  resolverSources,
  resolverBinding,
  validResolverCall,
} from './relations.mjs'
import { beginCost, finishCost } from './dev-cost.mjs'
import { checkMonitorBatch, monitorBinding, monitorRunner } from './monitor-audit.mjs'
import { normalize, scan, inventory, key, pack, unpack, priorities, refresh } from './archive.mjs'

const formatter = fileURLToPath(new URL('./formatter.exs', import.meta.url))
const read = (path) => (existsSync(path) ? readFileSync(path, 'utf8') : '')
const write = (path, data) => writeFileSync(path, JSON.stringify(data), { flag: 'wx' })
const elapsed = (start) => Math.round(performance.now() - start)
function publish(path, data) {
  const tmp = path + '.' + randomUUID()
  try {
    writeFileSync(tmp, pack(data), { flag: 'wx' })
    if (!unpack(read(tmp), data.version).data) throw new Error('invalid-staged-cache')
    renameSync(tmp, path)
  } finally {
    rmSync(tmp, { force: true })
  }
}

/** 核对 ExUnit 事件、完整身份及原生退出码，保留失败、跳过和排除状态。 */
export function collect(path, exit, dry = false, api, batch) {
  const lines = read(path).trim().split('\n')
  const end = JSON.parse(lines.pop())
  if (!Number.isFinite(end.suite?.run)) throw new Error('incomplete-suite')
  const rows = lines.map((line) => normalize(JSON.parse(line), api))
  if (
    !rows.length ||
    rows.some((row) => !['passed', 'failed', 'skipped', 'excluded'].includes(row.status))
  ) {
    throw new Error('invalid-events')
  }
  const failed = rows.some((row) => row.status === 'failed')
  if (exit !== (failed ? 2 : 0) || (dry && failed)) throw new Error('runner-exit')
  inventory(rows, [...new Set(rows.map((row) => row.file))])
  if (batch && end.suite.run >= 0) batch.suiteRunUs = end.suite.run
  return rows
}

/** 在指定 API 目录运行单个原生 Mix 批次，按选项附加事件格式器和共用探针。 */
export function runMix({ api, args, path, dry, files, stale, trace, audit, stream = false }) {
  const command = [
    '-r',
    formatter,
    '-S',
    'mix',
    ...(audit || trace ? ['run', '--no-start', audit ? monitorRunner : collector] : ['test']),
    ...args,
    '--formatter',
    'TestGraph.Formatter',
  ]
  if (dry) command.push('--dry-run')
  else command.push('--formatter', 'ExUnit.CLIFormatter')
  if (stale) command.push('--stale')
  const options = {
    cwd: api,
    stdio: 'inherit',
    env: {
      ...process.env,
      MIX_ENV: 'test',
      TESTGRAPH_EVENTS: path,
      TESTGRAPH_API: api,
      ...(trace ? { RESOLVER_TRACE_DIR: trace } : {}),
      ...(audit
        ? { TESTGRAPH_MONITOR_REPORT: audit.path, TESTGRAPH_MONITOR_BINDING: audit.binding }
        : {}),
    },
  }
  if (audit?.allDomains) options.env.TESTGRAPH_DOMAIN_AUDIT = '1'
  else delete options.env.TESTGRAPH_DOMAIN_AUDIT
  if (audit && !trace) delete options.env.RESOLVER_TRACE_DIR
  if (stream && !dry)
    return new Promise((done, reject) => {
      const child = spawn('elixir', [...command, ...files], options)
      child.once('error', reject)
      child.once('close', (code) => done(code ?? 1))
    })
  const result = spawnSync('elixir', [...command, ...files], options)
  if (result.error) throw result.error
  return result.status ?? 1
}

// 只读的发现缓存和失败提示分离。运行结果不能成为缩小下次验证范围的依据。
/** 共享完整发现与连续反馈的版本绑定，包含本树、原生命令、工具和环境。 */
export function discoveryContext(api, args, snapshot = scan(api)) {
  const tool = execFileSync('elixir', ['--version'], { cwd: api, encoding: 'utf8' })
  const version = digest({
    schema: 3,
    collectorVersion,
    api,
    args,
    tool,
    formatter: read(formatter),
    lock: snapshot.files['mix.lock'],
    project: snapshot.files['mix.exs'],
    config: Object.entries(snapshot.files).filter(([path]) => path.startsWith('config/')),
    env: Object.keys(process.env)
      .filter((key) =>
        /^(CI$|GITHUB_ACTIONS$|MIX_|ERL_|ELIXIR_|TEST_|SCENARIO_|INTERACTION_|EVENT_HUB_|MCP_|GRAPHQL_|TZ$)/.test(
          key,
        ),
      )
      .sort()
      .map((name) => [name, process.env[name]]),
  })
  return { snapshot, version, tool }
}

/** 只读核对本树热档案；Resolver 模块级历史直接调用仅提供优先反馈。 */
export function historicalResolverFeedback({ root, args, changed }) {
  const scope = 'resolver-module'
  const rejected = (reason) => ({ scope, reason, files: [], hits: 0 })
  const targets = new Set(resolverSources.map((file) => 'backend/api/' + file))
  const changedResolvers = changed.filter((file) => targets.has(file))
  if (!changedResolvers.length) return rejected('no-target-resolver-change')
  if (
    changed.some(
      (file) =>
        file.startsWith('backend/api/') &&
        !changedResolvers.includes(file) &&
        !/^(backend\/api\/test|backend\/api\/dev\/seed\/(cases\/)?__test__)\/.+_test\.exs$/.test(
          file,
        ),
    )
  ) {
    return rejected('shared-api-input-change')
  }
  const path = join(root, '.playwright/testgraph/discovery.json')
  if (!existsSync(path)) return rejected('cold')
  try {
    if (process.env.MIX_TEST_PARTITION || process.env.MIX_TEST_PARTITIONS || process.env.MIX_EXS) {
      return rejected('unsupported-mix-context')
    }
    const api = join(root, 'backend/api')
    const { snapshot, version } = discoveryContext(api, args)
    if (!available(snapshot)) return rejected('missing-target-source')
    const raw = read(path)
    const cached = unpack(raw, version)
    if (!cached.data) return rejected(cached.reason)
    const archive = cached.data
    const binding = resolverBinding(snapshot)
    if (
      !archive.resolverBinding ||
      archive.resolverBinding.shared !== binding.shared ||
      Object.keys(archive.resolverBinding.targets ?? {}).length !== resolverSources.length ||
      resolverSources.some(
        (file) =>
          typeof archive.resolverBinding.targets[file] !== 'string' ||
          (!changedResolvers.includes('backend/api/' + file) &&
            archive.resolverBinding.targets[file] !== binding.targets[file]),
      )
    ) {
      return rejected('resolver-baseline-mismatch')
    }
    inventory(archive.rows, snapshot.tests)
    if (
      Object.keys(archive.hashes).length !== snapshot.tests.length ||
      snapshot.tests.some((file) => archive.hashes[file] !== snapshot.files[file])
    ) {
      return rejected('test-input-change')
    }
    if (
      archive.rows.some(
        (row) =>
          !['passed', 'skipped', 'excluded'].includes(row.status) ||
          (row.calls != null &&
            (!Array.isArray(row.calls) ||
              row.calls.some((mfa) => !validResolverCall(mfa)) ||
              (row.calls.length && row.status !== 'passed'))),
      )
    ) {
      return rejected('invalid-resolver-identities')
    }
    const hits = relevant(archive.rows, changed, snapshot, archive)
    if (read(path) !== raw || scan(api).head !== snapshot.head) return rejected('input-drift')
    return {
      scope,
      reason: hits.length ? 'verified-historical-calls' : 'no-resolver-hits',
      files: [...new Set(hits.map((row) => row.file))],
      hits: hits.length,
      archiveDigest: digest(raw),
      version,
    }
  } catch (error) {
    return rejected('unavailable: ' + error.message)
  }
}

/** 协调原生验证、发现缓存和 V3 收据发布；缓存及影子提示不授予缩小范围的权限。 */
export async function daily({
  root,
  workspace,
  checkpoint,
  onProgress,
  args,
  changed,
  full,
  dir,
  run = runMix,
  measureCost = localVerification() && process.env.TESTGRAPH_DEV_COST !== '0',
  auditDomains = measureCost && process.env.TESTGRAPH_DOMAIN_AUDIT !== '0' && localVerification(),
  auditMonitor = process.env.TESTGRAPH_MONITOR_AUDIT === '1' && localVerification(),
  predict,
}) {
  if (process.env.MIX_TEST_PARTITION || process.env.MIX_TEST_PARTITIONS || process.env.MIX_EXS) {
    throw new Error('unsupported-mix-context')
  }
  const api = join(root, 'backend/api')
  const startedAt = Date.now()
  const start = performance.now()
  const id = randomUUID()
  const folder = join(dir, id)
  mkdirSync(folder, { recursive: true })
  const index = join(dir, 'discovery.json')
  const previous = join(dir, 'failures.json')
  const lock = join(dir, 'publish.lock')
  const generation = () => digest([read(previous), read(index)])
  const initial = generation()
  const times = {}
  const summary = { id, full, times, batches: [], failures: [], issues: [], feedbackOnly: true }
  const snapshot = scan(api)
  times.scan = elapsed(start)
  const { version, tool } = discoveryContext(api, args, snapshot)
  times.tools = elapsed(start) - times.scan
  let cost, shadowDigest, publishShadow
  if (measureCost) {
    const t = performance.now()
    try {
      cost = beginCost({
        api,
        root,
        workspace,
        version,
        snapshot,
        args,
        full,
        changed,
        dir,
        folder,
        id,
      })
    } catch {
      summary.cost = { available: false }
    }
    times.costSetup = elapsed(t)
  }
  // 在发现、原生执行之前独占写入，不从历史结果目录接受人工预测。
  const shadowPath = join(folder, 'shadow.json')
  if (cost) {
    const t = performance.now()
    try {
      const build = predict ?? (await import('./auto-shadow.mjs')).buildShadow
      const frozen = build({
        root,
        api,
        snapshot,
        changed,
        workspace,
        version,
        id,
        full,
        useCache: process.env.TESTGRAPH_SHADOW_CACHE !== '0',
        deferPublish: (fn) => {
          publishShadow = fn
        },
      })
      const seal = digest(frozen)
      write(shadowPath, frozen)
      shadowDigest = seal
      summary.shadow = {
        digest: seal,
        cache: frozen.analysis?.cache,
        feedbackOnly: true,
        requiresFull: true,
      }
    } catch {
      summary.shadow = { issue: 'prediction-unavailable', feedbackOnly: true, requiresFull: true }
    }
    times.shadow = elapsed(t)
  }
  const invoke = (name, files, dry = false, trace, audit) => {
    const path = join(folder, name + '.jsonl')
    const t = performance.now()
    const launchedAt = Date.now()
    const exit = run({ api, args, path, dry, files, trace, audit, stale: !full, stream: true })
    const end = (exit) => {
      times[name] = elapsed(t)
      return { path, exit, launchedAt }
    }
    return dry ? end(exit) : Promise.resolve(exit).then(end)
  }
  let plan, archive, capture
  const links = new Map()
  let batches = [[]]
  if (full) {
    try {
      const begin = performance.now()
      const cached = unpack(read(index), version)
      times.read = elapsed(begin)
      const prepared = refresh(snapshot, version, cached, (files) => {
        const { path, exit } = invoke('discovery', files, true)
        return collect(path, exit, true, api)
      })
      archive = prepared.data
      summary.cache = { mode: prepared.mode, refreshed: prepared.refreshed }
      times.maintain = elapsed(begin)
      const planning = performance.now()
      const history = unpack(read(previous), version)
      const hits = relevant(archive.rows, changed, snapshot, cached.data)
      const priority = priorities(snapshot, archive.rows, history.data?.rows, changed, hits)
      // 上轮失败时先确保及时反馈，延后关系刷新。只有新发现的文件才需要采集。
      if (
        available(snapshot) &&
        prepared.refreshed &&
        !priority.some((p) => p.reasons.includes('previous-failure'))
      ) {
        capture = new Set(prepared.dirty)
      }
      summary.trace = { requested: capture?.size ?? 0, hits: hits.length }
      const planned = planFull({
        workspace,
        version,
        head: snapshot.head,
        rows: archive.rows,
        files: snapshot.tests,
        cache: prepared.mode,
        priority,
      })
      plan = planned.plan
      summary.schedule = plan.policy.graph.mode
      summary.planDigest = plan.planDigest
      summary.priority = priority
      summary.history = history.reason ?? 'verified'
      summary.unknown = planned.decision.unknown
      write(join(folder, 'plan.json'), planned)
      batches = planned.batches
      times.plan = elapsed(planning)
    } catch (error) {
      summary.issues.push('native-fallback: ' + error.message)
      archive = null
      plan = null
    }
  } else summary.scope = 'native-stale'
  console.log(
    '[TestGraph]',
    id,
    JSON.stringify({
      cache: summary.cache,
      scope: summary.scope ?? 'full',
      priority: summary.priority?.slice(0, 3),
      priorityFiles: summary.priority?.length,
      issues: summary.issues,
      unknown: summary.unknown,
    }),
  )
  const actual = []
  let nativeExit = 0
  let evidenceFailed = false
  let after
  const valid = async () => {
    after = null
    if (await checkpoint()) after = scan(api)
    return after?.head === snapshot.head
  }
  if (plan && !(await valid())) {
    summary.issues.push('stale-plan')
    batches = [[]]
    archive = null
    plan = null
  }
  let auditContext
  if ((auditMonitor || auditDomains) && full) {
    summary.monitorAudit = { complete: false, feedbackOnly: true, extraWallMs: null, batches: [] }
    if (plan && snapshot.files['lib/groupher_server/monitor/findings/api_query.ex']) {
      auditContext = {
        id,
        version,
        head: snapshot.head,
        commit: workspace.candidateCommit,
        workspace: workspace.workspaceDigest,
        plan: plan.planDigest,
        allDomains: auditDomains,
        shadowDigest: shadowDigest ?? null,
      }
      summary.monitorAudit.context = auditContext
    } else summary.monitorAudit.reason = 'plan-or-target-unavailable'
  }
  let channel
  function observe(fn) {
    try {
      fn()
    } catch {
      summary.publication = 'unavailable'
      channel = null
    }
  }
  // 分片只复用原生发现，避免载入本地工作树和场景验证依赖。
  if (plan) {
    const { publication } = await import('./publication.mjs')
    observe(() => {
      channel = publication(root, plan, workspace, startedAt)
      summary.bind = channel.bind
      console.log('[TestGraph]', channel.bind.verificationId, 'attempt', channel.bind.attempt)
    })
  }
  for (const [i, files] of batches.entries()) {
    const label = 'batch-' + (i + 1)
    const trace =
      plan && capture && (!files.length || files.some((file) => capture.has(file)))
        ? join(folder, label + '-trace')
        : undefined
    let audit
    if (auditContext) {
      try {
        audit = {
          allDomains: auditDomains,
          path: join(folder, label + '-monitor.json'),
          binding: monitorBinding({ ...auditContext, label, files }),
        }
      } catch (error) {
        summary.monitorAudit.reason = error.message
      }
    }
    let offset = 0
    const timer =
      channel &&
      setInterval(
        () =>
          observe(() => {
            const lines = read(join(folder, label + '.jsonl'))
              .split('\n')
              .slice(offset, -1)
            const rows = lines
              .map((line) => JSON.parse(line))
              .filter((row) => row.file)
              .map((row) => normalize(row, api))
            channel?.progress(rows, rows.length ? 'progress' : 'heartbeat')
            offset += lines.length
          }),
        10000,
      )
    let output
    try {
      output = await invoke(label, files, false, trace, audit)
    } finally {
      clearInterval(timer)
    }
    const { path, exit } = output
    nativeExit ||= exit
    const batch = { label, exit, files: files.length, feedbackOnly: true }
    summary.batches.push(batch)
    try {
      if (!full && !exit && !read(path)) {
        batch.empty = true
        continue
      }
      const rows = collect(path, exit, false, api, batch)
      const first = rows[0].atUs
      if (Number.isFinite(first) && first >= output.launchedAt * 1000)
        batch.launchToFirstEventMs = first / 1000 - output.launchedAt
      if (files.length) inventory(rows, files)
      actual.push(...rows)
      observe(() => channel?.progress(rows))
      if (audit) {
        const t = performance.now()
        const receipt = { label, binding: audit.binding }
        summary.monitorAudit.batches.push(receipt)
        try {
          batch.auditBinding = audit.binding
          batch.identityDigest = digest(rows.map(key).sort())
          const data = JSON.parse(read(audit.path))
          const report = data.report
          Object.assign(receipt, {
            identityDigest: digest(
              [...report.tests, ...report.unexecuted].map((row) => key(normalize(row, api))).sort(),
            ),
            dropped: report.dropped,
            unknown: report.unknown.length,
            ambiguous: report.ambiguous,
            unattributed: report.unattributed,
          })
          Object.assign(
            receipt,
            checkMonitorBatch(data, audit.binding, rows, api, !!trace, tool, auditDomains),
          )
        } catch (error) {
          receipt.issue = error.message
        }
        receipt.checkMs = elapsed(t)
      }
      if (trace && !exit) {
        try {
          const confirmed = relations(
            JSON.parse(read(join(trace, 'runtime.json'))),
            rows,
            api,
            !!audit,
            !!audit?.allDomains,
          )
          for (const [id, calls] of confirmed) links.set(id, calls)
        } catch (error) {
          summary.issues.push(label + ': trace unavailable: ' + error.message)
        }
      }
      batch.tests = rows.length
      const failures = rows.filter((row) => row.status === 'failed')
      if (failures.length && !summary.firstFailure) {
        const { file, module, name, atUs } = failures[0]
        summary.firstFailure = { file, module, name, atUs }
      }
      summary.failures.push(...failures.map(key))
      summary.failureFiles = [
        ...new Set([...(summary.failureFiles ?? []), ...failures.map((row) => row.file)]),
      ]
      if (failures.length) onProgress?.({ failures: summary.failureFiles, receipt: path })
      console.log('[TestGraph]', label, rows.length, '项，失败', failures.length)
    } catch (error) {
      summary.issues.push(label + ': ' + error.message)
      evidenceFailed = true
    }
  }
  try {
    if (!(await valid())) throw new Error('input-drift')
    if (plan) {
      const ids = inventory(actual, snapshot.tests)
      const expected = plan.producers.flatMap((producer) => producer.items.map((item) => item.key))
      if (ids.size !== expected.length || expected.some((id) => !ids.has(id)))
        throw new Error('identity-drift')
      const observed = new Map(actual.map((row) => [key(row), row.status]))
      for (const row of archive.rows) {
        const status = observed.get(key(row))
        if (status !== row.status && !(status === 'failed' && row.status === 'passed')) {
          throw new Error('status-drift')
        }
      }
      summary.reconciled = ids.size
    }
  } catch (error) {
    summary.issues.push(error.message)
    evidenceFailed = true
  }
  let cacheIssue
  if (!summary.issues.length && actual.length) {
    try {
      const t = performance.now()
      const rows = actual
        .filter((row) => row.status === 'failed')
        .map(({ file, module, name }) => ({ file, module, name, hash: snapshot.files[file] }))
      const hashes = Object.fromEntries(rows.map((row) => [row.file, row.hash]))
      mkdirSync(lock)
      try {
        if (initial !== generation()) throw new Error('concurrent-update')
        publish(previous, { version, hashes, rows })
        if (
          archive &&
          !nativeExit &&
          summary.cache.mode !== 'hot' &&
          (!available(snapshot) || capture)
        ) {
          for (const row of archive.rows) {
            if (links.has(key(row))) row.calls = links.get(key(row))
          }
          summary.trace.collected = links.size
          archive.resolverBinding = resolverBinding(snapshot)
          publish(index, archive)
        }
      } finally {
        rmdirSync(lock)
      }
      times.publish = elapsed(t)
    } catch (error) {
      cacheIssue = error.message === 'concurrent-update' ? 'concurrent-update' : 'cache-unavailable'
      summary.issues.push(error.message)
      evidenceFailed = true
    }
  }
  // 本地证据异常仍使命令失败，但不能充当 ExUnit 的退出码。
  const status = nativeExit || Number(evidenceFailed)
  observe(() =>
    channel?.finish(
      actual,
      nativeExit,
      summary.reconciled === plan?.producers[0].items.length,
      cacheIssue,
    ),
  )
  const auditReport = summary.monitorAudit
  if (auditContext) {
    const a = summary.monitorAudit
    a.complete =
      !status &&
      !summary.issues.length &&
      !a.reason &&
      summary.reconciled === actual.length &&
      a.batches.length === batches.length &&
      a.batches.every((b) => !b.issue && b.reportDigest) &&
      a.batches.reduce((n, b) => n + b.total, 0) === actual.length
    a.hitFiles = [...new Set(a.batches.flatMap((b) => (b.hits ?? []).map((t) => t.file)))].sort()
    try {
      write(join(folder, 'monitor-audit.json'), a)
    } catch (error) {
      a.complete = false
      a.reason = error.message
    }
    summary.monitorAudit = {
      complete: a.complete,
      feedbackOnly: true,
      hitFiles: a.hitFiles.length,
      extraWallMs: null,
      reason: a.reason,
    }
  }
  summary.exit = status
  times.total = elapsed(start)
  if (cost) {
    const t = performance.now()
    try {
      let shadow
      if (shadowDigest) {
        try {
          const saved = JSON.parse(read(shadowPath))
          if (digest(saved) !== shadowDigest || saved.runId !== id) throw new Error()
          shadow = saved
        } catch {
          summary.shadow.issue = 'prediction-missing-or-drifted'
        }
      }
      if (publishShadow && shadow && after?.head === snapshot.head && !summary.issues.length) {
        const publishStart = performance.now()
        try {
          summary.shadow.published = publishShadow()
        } catch {
          summary.shadow.publishIssue = 'cache-unavailable'
        }
        times.shadowPublish = elapsed(publishStart)
      }
      const report = finishCost(cost, { summary, actual, after, plan, shadow })
      write(join(folder, 'dev-cost.json'), report)
      summary.cost = {
        available: true,
        complete: report.native.complete,
        shadow: report.contract.available,
      }
      try {
        const { reconcileShadow } = await import('./reconcile-shadow.mjs')
        const check = reconcileShadow({
          report,
          shadow,
          shadowDigest,
          plan,
          audit: auditReport,
          summary,
        })
        write(join(folder, 'shadow-review.json'), check)
        summary.shadow.complete = !!shadow && check.complete === true
        summary.shadow.issueCount = check.issues.length
        summary.shadow.states = Object.fromEntries(
          Object.entries(check.states ?? {}).map(([name, state]) => [name, state.status]),
        )
      } catch {
        summary.shadow.complete = false
        summary.shadow.issue ??= 'review-unavailable'
      }
    } catch {
      summary.cost = { available: false }
    }
    times.costFinalize = elapsed(t)
    times.total = elapsed(start)
  }
  write(join(folder, 'result.json'), summary)
  const { priority, failures, ...brief } = summary
  console.log(
    '[TestGraph]',
    JSON.stringify({ ...brief, priorityFiles: priority?.length, failures: failures.length }),
  )
  return summary
}

/** 为本地日常验证绑定工作树输入、监听漂移并管理本轮独占资源。 */
export async function runDaily(args, full, changed, base, { details = false, onProgress } = {}) {
  const root = resolve('.')
  const dir = join(root, '.playwright/testgraph')
  let watcher,
    launched = false
  try {
    mkdirSync(dir, { recursive: true })
    const { monitor } = await import('../verification/monitor.mjs')
    watcher = await monitor(root, dir, base)
    const workspace = watcher.version
    const checkpoint = async () => {
      const check = await watcher.checkpoint()
      return (
        check.coverage === 'monitored' &&
        !check.changed &&
        check.version?.workspaceDigest === workspace.workspaceDigest &&
        check.version.candidateCommit === workspace.candidateCommit
      )
    }
    const run = (request) => {
      if (!request.dry) launched = true
      return runMix(request)
    }
    const result = await daily({
      root,
      dir,
      args,
      changed,
      full,
      workspace,
      checkpoint,
      run,
      onProgress,
    })
    return details
      ? {
          exit: result.exit,
          inputDigest: digest(workspace),
          id: result.id,
          bind: result.bind,
          failures: result.failureFiles ?? [],
          complete: result.exit === 0 && result.reconciled > 0 && !result.issues.length,
          receipt: join(dir, result.id, 'result.json'),
        }
      : result.exit
  } catch (error) {
    if (launched) throw error
    console.warn('[TestGraph] 无法安全规划，保留原生验证', error.message)
    const result = spawnSync('mix', ['test', ...args, ...(full ? [] : ['--stale'])], {
      cwd: join(root, 'backend/api'),
      stdio: 'inherit',
    })
    if (result.error) throw result.error
    const exit = result.status ?? 1
    return details ? { exit, failures: [], complete: false, receipt: null } : exit
  } finally {
    await watcher?.close()
  }
}

/** 连续反馈最多两批原生 Mix，历史失败先行，其余反馈合并，逐批核对执行身份。 */
export async function runContinuousFeedback({
  root = resolve('.'),
  args,
  files,
  priorityFiles = [],
  session,
  attempt,
  onProgress,
}) {
  const folder = join(
    root,
    '.playwright/testgraph/continuous',
    session + '-' + attempt + '-' + randomUUID(),
  )
  mkdirSync(folder, { recursive: true })
  const api = join(root, 'backend/api')
  const result = { exit: 0, failures: [], complete: false, feedbackOnly: true, files, batches: [] }
  const receipt = join(folder, 'result.json')
  const priority = new Set(priorityFiles)
  const batches = [
    files.filter((file) => priority.has(file)),
    files.filter((file) => !priority.has(file)),
  ].filter((batch) => batch.length)
  for (const [index, batchFiles] of batches.entries()) {
    const path = join(folder, 'batch-' + index + '.jsonl')
    const exit = await runMix({ api, args, path, files: batchFiles, stream: true })
    result.exit ||= exit
    const rows = collect(path, exit, false, api)
    inventory(rows, batchFiles)
    result.failures.push(...rows.filter((row) => row.status === 'failed').map((row) => row.file))
    result.batches.push({ files: batchFiles, exit, events: path, rows })
    writeFileSync(receipt, JSON.stringify(result))
    onProgress?.({ failures: result.failures, receipt })
  }
  result.failures = [...new Set(result.failures)]
  writeFileSync(receipt, JSON.stringify(result))
  return { ...result, receipt }
}
