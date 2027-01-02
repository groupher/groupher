import { execFileSync } from 'node:child_process'
import { existsSync, lstatSync, readdirSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { registry, repoRoot, publicSnapshots, monitorSnapshot } from './registry.mjs'

/** 全局核对登记结构与归属；仅核对所选合同的文件，生成前允许产物缺失。 */
export function validateRegistry(entries, root, selected = entries, { outputs = false } = {}) {
  const names = new Set(),
    owned = new Map(),
    generators = new Set()
  const validPath = (file) =>
    typeof file === 'string' &&
    file.length > 0 &&
    !path.isAbsolute(file) &&
    path.normalize(file) === file &&
    !file.startsWith('../')
  for (const entry of entries) {
    if (!/^[a-z][a-z0-9-]*$/.test(entry.name) || names.has(entry.name))
      throw new Error(`Duplicate or invalid contract name: ${entry.name}`)
    names.add(entry.name)
    if (
      !entry.owner ||
      !['generated', 'derived', 'validated'].includes(entry.kind) ||
      !Array.isArray(entry.inputs) ||
      !entry.inputs.length ||
      !Array.isArray(entry.outputs) ||
      !Array.isArray(entry.checks)
    )
      throw new Error(`Invalid registry structure: ${entry.name}`)
    for (const file of [...entry.inputs, ...entry.outputs])
      if (!validPath(file)) throw new Error(`Invalid path: ${file}`)
    if (
      new Set(entry.inputs).size !== entry.inputs.length ||
      new Set(entry.outputs).size !== entry.outputs.length
    )
      throw new Error(`Duplicate path: ${entry.name}`)
    for (const file of entry.outputs) {
      if (owned.has(file))
        throw new Error(`Duplicate output: ${file} (${owned.get(file)}, ${entry.name})`)
      owned.set(file, entry.name)
    }
    if (
      entry.kind === 'validated'
        ? entry.generator || entry.outputs.length
        : !validPath(entry.generator) || !entry.outputs.length
    )
      throw new Error(`Invalid generator/outputs: ${entry.name}`)
    if (entry.generator) {
      if (generators.has(entry.generator))
        throw new Error(`Duplicate generator: ${entry.generator}`)
      generators.add(entry.generator)
    }
    const checks = new Set()
    for (const check of entry.checks) {
      const freshness = check.name === 'freshness'
      if (
        freshness &&
        (entry.kind === 'validated' ||
          Object.hasOwn(check, 'command') ||
          Object.hasOwn(check, 'cwd'))
      )
        throw new Error(`Freshness command must be derived from generator: ${entry.name}:freshness`)
      if (
        !check.name ||
        checks.has(check.name) ||
        !check.environment ||
        (check.failureSignals && check.failureSignals !== 'contracts-v1') ||
        (freshness
          ? !['bun', 'mix'].includes(check.environment)
          : !Array.isArray(check.command) ||
            !check.command.length ||
            check.command.some((part) => typeof part !== 'string' || !part) ||
            (check.cwd && !validPath(check.cwd)))
      )
        throw new Error(`Invalid check: ${entry.name}:${check.name}`)
      checks.add(check.name)
    }
    for (const name of entry.kind === 'validated'
      ? ['template', 'typescript', 'elixir']
      : ['freshness'])
      if (!checks.has(name)) throw new Error(`Missing required check: ${entry.name}:${name}`)
  }
  for (const entry of entries)
    for (const file of entry.inputs)
      if (
        owned.has(file) &&
        !(
          entry.name === 'mcp-tools' &&
          owned.get(file) === 'public-operations' &&
          publicSnapshots.includes(file)
        )
      )
        throw new Error(`Input/output ownership conflict: ${file}`)
  const exportIndex = entries.findIndex((entry) => entry.name === 'public-operations')
  const catalogIndex = entries.findIndex((entry) => entry.name === 'mcp-tools')
  if (
    catalogIndex !== -1 &&
    (exportIndex === -1 ||
      exportIndex >= catalogIndex ||
      publicSnapshots.some(
        (file) =>
          owned.get(file) !== 'public-operations' || !entries[catalogIndex].inputs.includes(file),
      ))
  ) {
    throw new Error('Public operations must export both snapshots before the MCP catalog')
  }
  if (exportIndex !== -1 && !entries[exportIndex].checks.some((check) => check.name === 'review'))
    throw new Error('Missing required check: public-operations:review')
  const packagePath = path.join(root, 'packages/contracts')
  const registeredJSON = new Set(
    entries
      .flatMap((entry) => [...entry.inputs, ...entry.outputs])
      .filter((file) => /^packages\/contracts\/[^/]+\.json$/.test(file)),
  )
  for (const item of readdirSync(packagePath, { withFileTypes: true })) {
    if (item.name.endsWith('.json') && !['package.json', 'tsconfig.json'].includes(item.name)) {
      const file = `packages/contracts/${item.name}`
      if (!item.isFile() || !registeredJSON.has(file))
        throw new Error(`Unregistered business JSON: ${file}`)
    }
  }
  for (const item of readdirSync(path.join(packagePath, 'scripts'), { withFileTypes: true }))
    if (
      /^generate-.*-contract\.mjs$/.test(item.name) &&
      (!item.isFile() || !generators.has(`packages/contracts/scripts/${item.name}`))
    )
      throw new Error(`Unregistered generator: ${item.name}`)
  for (const entry of selected) validateEntryFiles(entry, root, { outputs })
}

const failure = (code, message, files, repair) =>
  Object.assign(new Error(message), { reason: { code, message, files, repair } })

function validateEntryFiles(entry, root, { outputs }) {
  for (const file of entry.outputs) {
    let parent = root
    for (const segment of file.split(path.sep).slice(0, -1)) {
      parent = path.join(parent, segment)
      let parentStat
      try {
        parentStat = lstatSync(parent)
      } catch (error) {
        if (error.code === 'ENOENT') break
        throw error
      }
      if (parentStat.isSymbolicLink())
        throw failure(
          'unsafe_output_path',
          `Output parent must not be a symbolic link: ${path.relative(root, parent)} (output: ${file})`,
          [path.relative(root, parent), file],
          { message: 'Replace the symbolic link with an owned directory or correct the registry' },
        )
      if (!parentStat.isDirectory())
        throw failure(
          'unsafe_output_path',
          `Output parent must be a directory: ${path.relative(root, parent)} (output: ${file})`,
          [path.relative(root, parent), file],
          { message: 'Restore the output directory or correct the registry' },
        )
    }
    const target = path.join(root, file)
    let stat
    try {
      stat = lstatSync(target)
    } catch (error) {
      if (error.code !== 'ENOENT') throw error
    }
    // Phoenix 编译时会读取此快照，缺失时生成器本身也无法启动。
    if (!stat && file === monitorSnapshot) {
      const repair = {
        message:
          'Restore the reviewed monitor snapshot from version control before compiling Phoenix',
      }
      throw failure(
        'missing_bootstrap_snapshot',
        `Missing bootstrap snapshot: ${file}; repair: ${repair.message}`,
        [file],
        repair,
      )
    }
    if (stat && !stat.isFile())
      throw failure('unsafe_output_path', `Output must be a regular file: ${file}`, [file], {
        message: 'Restore a regular output file or correct the registry',
      })
  }
  for (const [type, files] of [
    ['input', entry.inputs],
    ['generator', entry.generator ? [entry.generator] : []],
    ['output', outputs ? entry.outputs : []],
  ]) {
    for (const file of files) {
      const target = path.join(root, file)
      if (!existsSync(target) || !lstatSync(target).isFile()) {
        const repair =
          type === 'output'
            ? `pnpm contracts:generate --only ${entry.name}`
            : 'restore the file or correct the registry'
        throw failure(`missing_${type}`, `Missing ${type}: ${file}; repair: ${repair}`, [file], {
          message: repair,
          ...(type === 'output' ? { command: `pnpm contracts:generate --only ${entry.name}` } : {}),
        })
      }
    }
  }
}

/** 核对完整预期检查集合，缺少任何通过记录均失败。 */
export function assertComplete(entries, passed) {
  const expected = entries.flatMap((entry) =>
    entry.checks.map((check) => `${entry.name}:${check.name}`),
  )
  const missing = expected.filter((id) => !passed.includes(id))
  if (missing.length) throw new Error(`Missing checks: ${missing.join(', ')}`)
}

const generatorCommand = (entry, check = false) => [
  'bun',
  entry.generator,
  ...(check ? ['--check'] : []),
]
const checkCommand = (entry, check) =>
  check.name === 'freshness' ? generatorCommand(entry, true) : check.command
const reason = (
  code,
  message,
  files = [],
  repair = { message: 'Correct the registry or command arguments and rerun the requested scope' },
) => ({ code, message, files, repair })

function registryReason(error, root) {
  const files = [...error.message.matchAll(/(?:packages|backend|frontend)\/[^\s(),:]+/g)].map(
    ([file]) => file,
  )
  const unregistered = error.message.match(/Unregistered generator: (.+)$/)
  if (unregistered) files.push(`packages/contracts/scripts/${unregistered[1]}`)
  if (error.path) files.push(path.relative(root, error.path))
  return reason('invalid_registry', error.message, [
    ...new Set(files.length ? files : ['packages/contracts/scripts/registry.mjs']),
  ])
}

function taskFailure(error, entry, check, root) {
  if (error.reason) return error.reason
  const rawDiagnostics = [error.stdout?.toString(), error.stderr?.toString()]
    .filter(Boolean)
    .join('\n')
    .trim()
  const protocol = check.name === 'freshness' || check.failureSignals === 'contracts-v1'
  const code =
    error.code === 'ENOENT' || (protocol && error.status === 11)
      ? 'environment_unavailable'
      : check.name === 'freshness' && error.status === 10
        ? 'output_drift'
        : 'check_failed'
  const diagnostics =
    code === 'output_drift'
      ? rawDiagnostics
      : rawDiagnostics.replace(
          /pnpm(?:\s+run)?\s+contracts:generate(?:\s+--only\s+[^\s'"`,;]+)?/g,
          '[unverified child generation advice omitted]',
        )
  const files = [
    ...entry.inputs,
    ...entry.outputs,
    ...(entry.generator ? [entry.generator] : []),
  ].filter((file) => diagnostics.includes(file) || diagnostics.includes(path.join(root, file)))
  const repair =
    code === 'environment_unavailable'
      ? {
          message: `Prepare the ${check.environment} environment and dependencies, then rerun the check`,
          command: `pnpm contracts:check --only ${entry.name}`,
        }
      : code === 'output_drift'
        ? {
            message: 'Regenerate the selected contract and rerun the check',
            command: `pnpm contracts:generate --only ${entry.name}`,
          }
        : {
            message:
              'Inspect the reported inputs, generator or implementation and fix the failure, then rerun the check',
            command: `pnpm contracts:check --only ${entry.name}`,
          }
  return reason(
    code,
    `Check ${entry.name}:${check.name} ${code === 'environment_unavailable' ? 'requires an unavailable environment' : `exited with code ${error.status ?? 'unknown'}`}${diagnostics ? `: ${diagnostics.slice(0, 4000)}` : error.message ? `: ${error.message}` : ''}`,
    files.length ? files : code === 'output_drift' ? entry.outputs : [],
    repair,
  )
}

function parseRequest(arguments_, entries, result) {
  const args = [...arguments_]
  const mode = args.shift()
  let json = false
  if (!['report', 'check', 'generate'].includes(mode))
    throw failure(
      'invalid_arguments',
      'Usage: contracts.mjs report|check|generate [--only name] [--kind generated] [--json]',
      [],
      { message: 'Choose report, check or generate' },
    )
  let selected = entries
  while (args.length) {
    const flag = args.shift()
    if (flag === '--json' && !json) {
      json = true
      continue
    }
    const value = args.shift()
    if (!value || !['--only', '--kind'].includes(flag))
      throw failure('invalid_arguments', `Unknown argument: ${flag}`, [], {
        message: 'Use optional --only <contract>, --kind <mode>, and --json for report/check',
      })
    result.scope[flag === '--only' ? 'only' : 'kind'].push(value)
    selected = selected.filter((entry) =>
      flag === '--only' ? entry.name === value : entry.kind === value,
    )
    if (!selected.length)
      throw failure('unknown_selection', `Unknown selection: ${flag} ${value}`, [], {
        message: 'Inspect pnpm contracts:report --json for available contracts',
      })
  }
  if (json && mode === 'generate')
    throw failure('invalid_arguments', 'JSON output supports report and check only', [], {
      message: 'Use pnpm contracts:report --json or pnpm contracts:check --json',
    })
  return { mode, selected }
}

function createResult(args) {
  return {
    schemaVersion: 1,
    producer: 'contracts',
    mode: args[0],
    scope: {
      type: args.some((arg) => arg === '--only' || arg === '--kind') ? 'selected' : 'full',
      only: [],
      kind: [],
      contractIds: [],
      checkIds: [],
    },
    state: args[0] === 'report' ? 'planned' : 'finished',
    verdict: 'incomplete',
    freshness: 'unknown',
    summary: { planned: 0, passed: 0, failed: 0, blocked: 0, notRun: 0 },
    contracts: [],
    issues: [],
    exitCode: 0,
  }
}

function describeSelection(result, selected) {
  result.contracts = selected.map((entry) => ({
    id: entry.name,
    name: entry.name,
    kind: entry.kind,
    owner: entry.owner,
    inputs: entry.inputs,
    outputs: entry.outputs,
    generator: entry.generator ?? null,
    checks: (result.mode === 'generate'
      ? entry.checks.filter((check) => check.name === 'freshness')
      : entry.checks
    ).map((check) => ({
      id: `${entry.name}:${check.name}`,
      name: check.name,
      environment: check.environment,
      ...(check.failureSignals ? { failureSignals: check.failureSignals } : {}),
      command: checkCommand(entry, check),
      cwd: check.cwd || '.',
      status: 'planned',
      state: 'planned',
      verdict: 'incomplete',
      reason: null,
    })),
  }))
  result.scope.contractIds = result.contracts.map((entry) => entry.id)
  result.scope.checkIds = result.contracts.flatMap((entry) => entry.checks.map((check) => check.id))
}

function summarize(result) {
  const tasks = result.contracts.flatMap((entry) => entry.checks)
  result.summary = { planned: tasks.length, passed: 0, failed: 0, blocked: 0, notRun: 0 }
  for (const task of tasks) result.summary[task.status === 'planned' ? 'notRun' : task.status]++
  if (result.issues.length || result.summary.failed) result.verdict = 'failed'
  else if (
    result.mode !== 'report' &&
    tasks.length &&
    tasks.every((task) => task.status === 'passed')
  )
    result.verdict = 'passed'
  else result.verdict = 'incomplete'
  result.exitCode =
    result.issues.length ||
    (result.mode !== 'report' &&
      result.verdict !== 'passed' &&
      !(result.mode === 'generate' && !tasks.length))
      ? 1
      : 0
}

function execute(command, cwd, id, logs) {
  const [executable, ...arguments_] = command
  try {
    const stdout = execFileSync(executable, arguments_, { cwd, stdio: 'pipe', encoding: 'utf8' })
    logs.set(id, { stdout })
  } catch (error) {
    logs.set(id, {
      failed: true,
      stdout: error.stdout?.toString(),
      stderr: error.stderr?.toString(),
    })
    throw error
  }
}

function setFailure(task, failureReason, { prerequisite = false } = {}) {
  task.reason = failureReason
  task.status =
    prerequisite || failureReason.code === 'environment_unavailable' ? 'blocked' : 'failed'
  task.state = prerequisite ? 'planned' : 'finished'
  task.verdict = task.status === 'failed' ? 'failed' : 'incomplete'
}

function evaluateRequest(args, entries, root) {
  const result = createResult(args),
    logs = new Map()
  try {
    const { mode, selected } = parseRequest(args, entries, result)
    describeSelection(result, selected)
    if (mode === 'report') {
      summarize(result)
      return { result, logs }
    }
    validateRegistry(entries, root, [])
    const prerequisites = new Map()
    for (const entry of selected) {
      try {
        // 全量生成时，Phoenix 先恢复公开快照；单独生成 MCP 时必须提供两份快照。
        const restoring =
          mode === 'generate' &&
          entry.name === 'mcp-tools' &&
          selected.some((item) => item.name === 'public-operations')
        const candidate = restoring
          ? { ...entry, inputs: entry.inputs.filter((file) => !publicSnapshots.includes(file)) }
          : entry
        validateEntryFiles(candidate, root, { outputs: mode === 'check' })
      } catch (error) {
        prerequisites.set(entry.name, error.reason || registryReason(error, root))
      }
    }
    // 任何选中项未通过生成前置检查时，全部生成器保持未执行。
    if (mode === 'generate' && prerequisites.size) {
      for (const entry of result.contracts)
        for (const task of entry.checks) {
          const prerequisite =
            prerequisites.get(entry.id) ||
            reason(
              'generation_preflight_failed',
              'Generation was not started because another selected contract failed preflight',
              [...new Set([...prerequisites.values()].flatMap((item) => item.files))],
              { message: 'Resolve all selected contract prerequisites before retrying' },
            )
          setFailure(task, prerequisite, { prerequisite: true })
        }
      result.issues.push(...prerequisites.values())
    } else {
      for (const [index, entry] of selected.entries()) {
        const contract = result.contracts[index]
        const prerequisite = prerequisites.get(entry.name)
        if (
          mode === 'generate' &&
          result.contracts
            .slice(0, index)
            .some((item) =>
              item.checks.some((task) => task.status === 'failed' || task.status === 'blocked'),
            )
        )
          break
        if (mode === 'generate' && entry.generator) {
          try {
            execute(generatorCommand(entry), root, `generate:${entry.name}`, logs)
            validateEntryFiles(entry, root, { outputs: true })
          } catch (error) {
            const failed = taskFailure(
              error,
              entry,
              { name: 'generate', environment: 'bun', failureSignals: 'contracts-v1' },
              root,
            )
            for (const task of contract.checks) setFailure(task, failed)
            continue
          }
        }
        for (const task of contract.checks) {
          if (prerequisite) {
            setFailure(task, prerequisite, { prerequisite: true })
            continue
          }
          try {
            execute(task.command, path.resolve(root, task.cwd), task.id, logs)
            task.state = 'finished'
            task.status = 'passed'
            task.verdict = 'passed'
          } catch (error) {
            setFailure(task, taskFailure(error, entry, task, root))
          }
        }
      }
    }
  } catch (error) {
    result.issues.push(error.reason || registryReason(error, root))
  }
  summarize(result)
  return { result, logs }
}

function renderText(result, logs) {
  const printLogs = (id) => {
    const log = logs.get(id)
    if (log?.failed) return
    if (log?.stdout) process.stdout.write(log.stdout)
    if (log?.stderr) process.stderr.write(log.stderr)
  }
  if (result.mode === 'report' && !result.issues.length) {
    for (const entry of result.contracts)
      console.log(
        `${entry.name}: ${entry.kind}; inputs=${entry.inputs.join(', ')}; outputs=${entry.outputs.join(', ') || '(none)'}; checks=${entry.checks.map((check) => check.name).join(', ')}`,
      )
    return
  }
  for (const entry of result.contracts) {
    if (result.mode === 'generate') {
      printLogs(`generate:${entry.id}`)
      if (entry.kind === 'validated')
        console.log(`${entry.name}: validation only; run pnpm contracts:check --only ${entry.name}`)
    }
    for (const task of entry.checks) {
      printLogs(task.id)
      if (task.status === 'passed') console.log(`PASS ${task.id}`)
      else if (task.reason) {
        const { message, repair } = task.reason
        const repairText = message.includes('; repair:')
          ? ''
          : `; repair: ${repair.message}${repair.command && repair.command !== repair.message ? ` (${repair.command})` : ''}`
        console.error(
          `${task.status === 'blocked' ? 'BLOCKED' : 'FAIL'} ${task.id}; ${message}${repairText}`,
        )
      }
    }
  }
  if (result.exitCode) {
    const missing = result.contracts
      .flatMap((entry) => entry.checks)
      .filter((task) => task.status !== 'passed')
      .map((task) => task.id)
    const displayed = new Set(
      result.contracts.flatMap((entry) => entry.checks).map((task) => task.reason?.message),
    )
    const unseenIssues = result.issues.filter((issue) => !displayed.has(issue.message))
    throw new Error(
      unseenIssues.length
        ? unseenIssues.map((issue) => issue.message).join('\n')
        : `Missing checks: ${missing.join(', ')}`,
    )
  }
  console.log(
    `Contracts ${result.mode}: ${result.summary.passed}/${result.summary.planned} checks passed${result.mode === 'check' && result.scope.type === 'full' ? ' (complete registry)' : ' (selected scope)'}`,
  )
}

/** 统一解析和执行合同任务；文本与 JSON 仅渲染同一结果，JSON 不输出子进程日志。 */
export function runContracts(args = process.argv.slice(2), entries = registry, root = repoRoot) {
  // 无筛选参数的报告继续输出公开 GraphQL 签名，支持对指定基线做差异审查。
  if (
    args[0] === 'report' &&
    !args.some((arg) => ['--only', '--kind', '--json'].includes(arg)) &&
    (args.length === 1 || args[1] === '--check' || !args[1].startsWith('-'))
  ) {
    execFileSync(
      'bun',
      ['packages/contracts/scripts/report-public-contract.mjs', ...args.slice(1)],
      { cwd: root, stdio: 'inherit' },
    )
    return { exitCode: 0 }
  }
  const { result, logs } = evaluateRequest(args, entries, root)
  if (args.includes('--json')) console.log(JSON.stringify(result))
  else renderText(result, logs)
  return result
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    process.exitCode = runContracts().exitCode
  } catch (error) {
    console.error(error.message)
    process.exitCode = 1
  }
}
