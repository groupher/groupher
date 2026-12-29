import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { copyFileSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

test('Elixir 提交检查只读取 index，保留 HEAD 已有 SQL 的数量基线', (t) => {
  const cwd = mkdtempSync(join(tmpdir(), 'groupher-index-'))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const api = join(cwd, 'backend/api')
  for (const dir of ['lib/groupher_server', 'test', 'scripts'])
    mkdirSync(join(api, dir), { recursive: true })
  for (const file of ['check_raw_sql.exs', 'rewrite_wrapped_inline_do.exs']) {
    copyFileSync(
      join(import.meta.dirname, '../backend/api/scripts', file),
      join(api, 'scripts', file),
    )
  }

  const git = (...args) => execFileSync('git', args, { cwd })
  const lint = () =>
    spawnSync('bun', [join(import.meta.dirname, 'check-backend-staged.mjs')], {
      cwd,
      encoding: 'utf8',
    })
  const write = (name, content) => writeFileSync(join(api, name), content)
  const file = 'test/with space.exs'
  const legacy = 'Repo.query!(statement)\n'
  git('init', '-q')
  write(file, legacy)
  write('lib/groupher_server/cms.ex', 'defmodule GroupherServer.CMS do\nend\n')
  git('add', '.')
  git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'baseline')

  write(
    'lib/groupher_server/read.ex',
    `defmodule GroupherServer.Read do
  alias GroupherServer.{
    CMS, # 这里的点号不属于模块名。
    Repo
  }
  alias CMS.Query
end
`,
  )
  write(file, legacy + '# staged\n')
  git('add', '.')
  write(file, legacy.repeat(2))
  write('test/untracked.exs', legacy)
  write('lib/groupher_server/cms.ex', '  alias GroupherServer.{CMS.Query}\n')
  const clean = lint()
  assert.equal(clean.status, 0, clean.stdout + clean.stderr)

  write('test/alias.exs', '  alias GroupherServer.{\n    CMS.Query, Repo\n  }\n')
  write('lib/inline.ex', 'defmodule Example do\n  def run,\n    do: :ok\nend\n')
  git('add', '--', 'backend/api/test/alias.exs', 'backend/api/lib/inline.ex', 'backend/api/' + file)
  for (const name of [file, 'test/alias.exs', 'lib/inline.ex']) write(name, '# fixed locally\n')
  const before = git('write-tree').toString()
  const bad = lint()
  assert.equal(bad.status, 1, bad.stderr)
  assert.match(bad.stderr, /test\/with space.exs:2: use an Ecto query/)
  assert.match(bad.stderr, /alias.exs:1: GroupherServer root groups/)
  assert.match(bad.stdout, /lib\/inline.ex: 1/)
  assert.equal(git('write-tree').toString(), before)
  assert.equal(readFileSync(join(api, file), 'utf8'), '# fixed locally\n')
})
