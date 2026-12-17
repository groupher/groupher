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
  const lint = () => spawnSync('elixir', [checker], {
    cwd, encoding: 'utf8', env: { ...process.env, RAW_SQL_BASE: 'HEAD' },
  })
  const legacy = 'Repo.query!(statement)\n'
  write('lib/example.ex', legacy)
  git('add', '.')
  git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'baseline')
  write('lib/example.ex', legacy + '# Repo.query!(ignored)\nfragment("statement_timestamp()")\n')
  assert.equal(lint().status, 0)
  write('lib/example.ex', legacy.repeat(2))
  write('test/example.exs', 'Ecto.Adapters.SQL.query!(Repo, statement)\nfragment("SELECT 1")\nimport Ecto.Adapters.SQL, only: [query!: 2]\nquery!(Repo, sql)\n')
  const result = lint()
  assert.equal(result.status, 1)
  for (const location of ['lib/example.ex:2:', 'test/example.exs:1:', 'test/example.exs:2:', 'test/example.exs:4:'])
    assert.ok(result.stderr.includes(location), result.stderr)
})
