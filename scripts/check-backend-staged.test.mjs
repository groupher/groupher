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
      env: { ...process.env, GIT_DIR: join(cwd, '.git'), GIT_WORK_TREE: cwd },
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
  mkdirSync(join(cwd, 'scripts/ci'), { recursive: true })
  writeFileSync(join(cwd, 'scripts/ci/native-helper.exs'), 'IO.puts("standalone")\n')
  git('add', '--', 'scripts/ci/native-helper.exs')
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

test('Context hook直接入口保留Mix alias全部静态命令、范围和失败传播', () => {
  const root = join(import.meta.dirname, '..')
  const mix = readFileSync(join(root, 'backend/api/mix.exs'), 'utf8')
  const alias = mix.match(/"lint\.context": \[([\s\S]*?)\n\s*\],/)[1]
  const expected = [...alias.matchAll(/"cmd ([^"]+)"/g)].map((m) => m[1].replaceAll('../../', ''))
  const scripts = JSON.parse(readFileSync(join(root, 'package.json'))).scripts
  const names = [
    'check:backend-context-v2',
    'check:cms-query-boundary',
    'check:cms-facade-boundary',
  ]
  const actual = names.flatMap((name) => scripts[name].split(' && '))
  assert.deepEqual(actual, expected)
  const hook = readFileSync(join(root, 'lefthook.yml'), 'utf8')
    .split('    - name: check backend context layout\n')[1]
    .split('\n    - name:')[0]
  assert.ok(hook.includes('files: bun scripts/lefthook-files.mjs backend/api'))
  assert.ok(hook.includes(names.map((name) => `pnpm ${name}`).join(' &&\n        ')))
  for (const name of ['backend-context-v2', 'cms-query-boundary', 'cms-facade-boundary']) {
    const source = readFileSync(join(root, `scripts/check-${name}.mjs`), 'utf8')
    assert.doesNotMatch(
      source,
      /process\.(?:env|cwd)/,
      '这些纯源码检查不消费Mix/DB运行时环境或调用cwd',
    )
  }
})
