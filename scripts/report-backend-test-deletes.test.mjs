import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

test('整表删除只报告静态来源，跳过有条件和动态查询，解析错误须可见', (t) => {
  const cwd = mkdtempSync(join(tmpdir(), 'groupher-deletes-'))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  mkdirSync(join(cwd, 'test'))
  const file = join(cwd, 'test/example.exs')
  const report = () =>
    spawnSync(
      'elixir',
      [join(import.meta.dirname, '../backend/api/scripts/report_test_deletes.exs')],
      { cwd, encoding: 'utf8' },
    )
  writeFileSync(
    file,
    `Repo.delete_all(Item)
GroupherServer.Repo.delete_all(from(r in CMS.Row), timeout: 500)
Ecto.Query.from(x in Entry) |> Repo.delete_all()
"items" |> Repo.delete_all(timeout: 500)
Repo.delete_all(from(x in Scoped, where: x.id == ^id))
Scoped |> where(id: ^id) |> Repo.delete_all()
Repo.delete_all(query)
# Repo.delete_all(Comment)
"Repo.delete_all(String)"
`,
  )
  const result = report()
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(result.stdout.trim().split('\n'), [
    'test/example.exs:1  Item',
    'test/example.exs:2  CMS.Row',
    'test/example.exs:3  Entry',
    'test/example.exs:4  "items"',
    '疑似无条件删除共 4 处，仅报告。',
  ])
  writeFileSync(file, 'Repo.delete_all(')
  assert.notEqual(report().status, 0)
})
