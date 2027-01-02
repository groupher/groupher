import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const checker = fileURLToPath(new URL('../backend/api/scripts/check_raw_sql.exs', import.meta.url))

test('checks changed and untracked Elixir calls against the review base', (t) => {
  const cwd = mkdtempSync(join(tmpdir(), 'groupher-sql-lint-'))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const git = (...args) => execFileSync('git', args, { cwd })
  git('init', '-q')
  for (const dir of ['lib', 'test']) mkdirSync(join(cwd, dir))
  const write = (name, source) => writeFileSync(join(cwd, name), source)
  const lint = () =>
    spawnSync('elixir', [checker], {
      cwd,
      encoding: 'utf8',
      env: { ...process.env, RAW_SQL_BASE: 'HEAD' },
    })
  const legacy = 'Repo.query!(statement)\n'
  write('lib/example.ex', legacy)
  git('add', '.')
  git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'baseline')
  write('lib/example.ex', legacy + '# Repo.query!(ignored)\nfragment("statement_timestamp()")\n')
  assert.equal(lint().status, 0)
  write('lib/example.ex', legacy.repeat(2))
  write(
    'test/example.exs',
    'Ecto.Adapters.SQL.query!(Repo, statement)\nfragment("SELECT 1")\nimport Ecto.Adapters.SQL, only: [query!: 2]\nquery!(Repo, sql)\n',
  )
  const result = lint()
  assert.equal(result.status, 1)
  for (const location of [
    'lib/example.ex:2:',
    'test/example.exs:1:',
    'test/example.exs:2:',
    'test/example.exs:4:',
  ])
    assert.ok(result.stderr.includes(location), result.stderr)
})

test('真实merge上下文只容许任一父提交已有调用，拒绝重复和全新SQL', (t) => {
  const cwd = mkdtempSync(join(tmpdir(), 'groupher-sql-merge-'))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const git = (...args) => execFileSync('git', args, { cwd, encoding: 'utf8' })
  const commit = (message) =>
    git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', message)
  git('init', '-q')
  mkdirSync(join(cwd, 'lib'))
  const file = join(cwd, 'lib/example.ex'),
    left = 'Repo.query!(left_statement)\n',
    right = 'Repo.query!(right_statement)\n'
  writeFileSync(file, '# baseline\n')
  git('add', '.')
  commit('baseline')
  const base = git('rev-parse', 'HEAD').trim()
  writeFileSync(file, right)
  git('add', '.')
  commit('incoming')
  const incoming = git('rev-parse', 'HEAD').trim()
  git('checkout', '--detach', base)
  writeFileSync(file, left)
  git('add', '.')
  commit('local')
  const merge = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'merge', '--no-commit', '--no-ff', incoming], {
    cwd,
    encoding: 'utf8',
  })
  assert.equal(merge.status, 1, `fixture需要真实未决merge上下文: ${merge.stderr}`)
  writeFileSync(file, left + right)
  git('add', '.')
  const lint = () =>
    spawnSync('elixir', [checker, '--staged', cwd, 'lib/example.ex'], { cwd, encoding: 'utf8' })
  assert.equal(lint().status, 0)
  writeFileSync(file, left + right + right + 'Repo.query!(new_statement)\n')
  git('add', '.')
  const bad = lint()
  assert.equal(bad.status, 1)
  assert.match(bad.stderr, /lib\/example.ex:3:/)
  assert.match(bad.stderr, /lib\/example.ex:4:/)
})
