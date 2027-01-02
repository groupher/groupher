// 仅读取 index。部分暂存时，工作区的修复或错误都不应改变本次提交的检查结果。
import { execFileSync, spawnSync } from 'node:child_process'
import { lstatSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'

const root = path.resolve('.')
const api = path.join(root, 'backend/api')
const git = (...args) =>
  execFileSync('git', args, { cwd: root, encoding: 'utf8' }).split('\0').filter(Boolean)
const files = git(
  'diff',
  '--cached',
  '--relative=backend/api',
  '--no-renames',
  '--diff-filter=AMT',
  '--name-only',
  '-z',
  '--',
  'backend/api/lib',
  'backend/api/test',
  'backend/api/scripts',
).filter((file) => /\.exs?$/.test(file))
if (!files.length) process.exit(0)

const snapshot = mkdtempSync(path.join(tmpdir(), 'groupher-staged-'))
const staged = path.join(snapshot, 'backend/api')
const check = (command, args, cwd) => {
  const result = spawnSync(command, args, {
    cwd,
    stdio: 'inherit',
    env: { ...process.env, GIT_WORK_TREE: root },
  })
  if (result.error) throw result.error
  if (result.status !== 0) process.exitCode = 1
}

try {
  // 模块命名检查还依赖根模块清单。只把这些声明作为上下文，不检查其他文件。
  const roots = git('ls-files', '-z', '--', ':(glob)backend/api/lib/groupher_server/*.ex').map(
    (file) => file.replace(/^backend\/api\//, ''),
  )
  const inputs = [...new Set([...files, ...roots])]
  execFileSync('git', ['checkout-index', '--prefix=' + snapshot + '/', '-z', '--stdin'], {
    input: inputs.map((file) => 'backend/api/' + file).join('\0') + '\0',
  })
  for (const file of inputs) {
    if (!lstatSync(path.join(staged, file)).isFile())
      throw new Error('暂存区 Elixir 源码必须为普通文件：' + file)
  }
  const sources = files.filter((file) => !file.startsWith('scripts/'))
  if (sources.length) {
    check('elixir', ['scripts/check_raw_sql.exs', '--staged', staged, ...sources], api)
    const inline = sources.filter((file) => !file.startsWith('test/performance/interaction_a0/'))
    if (inline.length)
      check(
        'elixir',
        [path.join(api, 'scripts/rewrite_wrapped_inline_do.exs'), '--check', ...inline],
        staged,
      )
  }
  const modules = files.filter((file) => !file.startsWith('test/performance/interaction_a0/'))
  if (modules.length)
    check(
      'bun',
      [path.join(import.meta.dirname, 'check-elixir-module-style.mjs'), '--staged', ...modules],
      snapshot,
    )
} finally {
  rmSync(snapshot, { recursive: true, force: true })
}
