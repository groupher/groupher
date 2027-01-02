import { spawnSync } from 'node:child_process'

const projectArgs = process.argv.slice(2)
const bunArgs = ['check', '--no-script', '--no-pretty', '--all', '--incremental', ...projectArgs]

function run(args, stdio) {
  const result = spawnSync(process.execPath, args, { stdio, encoding: 'utf8' })
  if (result.error) throw result.error
  return result
}

function diagnostics(result) {
  const groups = []
  for (const line of `${result.stdout}\n${result.stderr}`.split('\n')) {
    if (/error TS\d+:/.test(line)) groups.push(line.trim())
    else if (groups.length && /^\s+\S/.test(line)) groups[groups.length - 1] += `\n${line.trim()}`
  }
  return groups.sort()
}

if (process.env.TYPECHECK_PARITY !== '1') {
  process.exitCode = run(bunArgs, 'inherit').status ?? 1
} else {
  const baseline = run(
    ['x', '--bun', '--no-install', 'tsc', '--noEmit', '--pretty', 'false', ...projectArgs],
    'pipe',
  )
  const candidate = run(bunArgs, 'pipe')
  process.stdout.write(baseline.stdout)
  process.stderr.write(baseline.stderr)
  process.stdout.write(candidate.stdout)
  process.stderr.write(candidate.stderr)
  const sameSuccess = (baseline.status === 0) === (candidate.status === 0)
  const sameDiagnostics =
    JSON.stringify(diagnostics(baseline)) === JSON.stringify(diagnostics(candidate))
  if (!sameSuccess || !sameDiagnostics) {
    console.error('TypeScript and Bun check diagnostics differ')
    process.exitCode = 1
  } else {
    console.log('TypeScript and Bun check diagnostics agree')
    process.exitCode = candidate.status ?? 1
  }
}
