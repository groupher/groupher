import assert from 'node:assert/strict'
import { spawnSync, execFileSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import test from 'node:test'
const script = resolve('scripts/ci/backend-db-template.mjs')
test('空迁移模板只恢复匹配输入和内容到新库，非空库、错环境及污染模板均失败', () => {
  const root = mkdtempSync(join(tmpdir(), 'backend-db-template-'))
  try {
    mkdirSync(join(root, 'backend/api/config'), { recursive: true })
    mkdirSync(join(root, 'bin'))
    writeFileSync(join(root, 'backend/api/config/test.exs'), '# configuration')
    execFileSync('git', ['init', '-q', root])
    execFileSync('git', ['add', '.'], { cwd: root })
    execFileSync(
      'git',
      [
        '-c',
        'user.name=Fixture',
        '-c',
        'user.email=fixture@example.invalid',
        'commit',
        '-qm',
        'fixture',
      ],
      { cwd: root },
    )
    writeFileSync(
      join(root, 'bin/docker'),
      `#!/bin/sh
case "$*" in
 *pg_dumpall*) printf 'CREATE ROLE postgres;\nALTER ROLE postgres WITH SUPERUSER;\nCREATE ROLE unrelated;\nCREATE ROLE cms_ticket_write;\nALTER ROLE cms_ticket_write WITH NOSUPERUSER INHERIT NOCREATEROLE NOCREATEDB NOLOGIN NOREPLICATION NOBYPASSRLS;\nGRANT cms_ticket_write TO postgres;' ;;
 *pg_dump*) printf 'immutable-clean-migration-template' ;;
 *psql*) printf '%s' "$OBJECT_COUNT" ;;
 *pg_restore*) cat >> "$MOCK_EVENTS" ;;
 *createdb*) echo createdb >> "$MOCK_EVENTS" ;;
 *) exit 1 ;;
esac
`,
      { mode: 0o755 },
    )
    const run = (mode, environment = 'test', extra = {}) =>
      spawnSync(
        process.execPath,
        [
          script,
          mode,
          environment,
          mode === 'produce' ? 'backend-template' : 'groupher-postgres',
          mode === 'produce'
            ? `groupher_compilation_${environment}`
            : environment === 'dev'
              ? 'groupher_e2e_123'
              : 'groupher_ci_javascript_1_test',
        ],
        {
          cwd: root,
          encoding: 'utf8',
          env: {
            ...process.env,
            PATH: `${join(root, 'bin')}:${process.env.PATH}`,
            GITHUB_ACTIONS: 'true',
            GITHUB_RUN_ID: '123',
            GITHUB_RUN_ATTEMPT: '1',
            OBJECT_COUNT: '0',
            MOCK_EVENTS: join(root, 'events'),
            ...extra,
          },
        },
      )
    assert.equal(run('produce').status, 0)
    const roles = readFileSync(join(root, 'backend/api/_build/test/.ci-db/test-roles.sql'), 'utf8')
    assert.ok(!roles.includes('CREATE ROLE postgres'))
    assert.ok(!roles.includes('unrelated'))
    assert.equal(run('restore').status, 0)
    assert.equal(run('restore', 'test', { GITHUB_RUN_ATTEMPT: '2' }).status, 0)
    assert.notEqual(run('restore', 'test', { GITHUB_RUN_ID: '456' }).status, 0)
    assert.equal(run('restore-empty').status, 0)
    assert.match(readFileSync(join(root, 'events'), 'utf8'), /createdb/)
    assert.notEqual(run('restore-empty', 'test', { OBJECT_COUNT: '1' }).status, 0)
    assert.notEqual(run('restore', 'dev').status, 0)
    writeFileSync(join(root, 'backend/api/config/test.exs'), '# changed migration configuration')
    assert.notEqual(run('restore').status, 0)
    writeFileSync(join(root, 'backend/api/config/test.exs'), '# configuration')
    writeFileSync(join(root, 'backend/api/_build/test/.ci-db/test.dump'), 'corrupt')
    assert.notEqual(run('restore').status, 0)
    mkdirSync(join(root, 'backend/api/_build/dev/.ci-db'), { recursive: true })
    writeFileSync(
      join(root, 'backend/api/_build/dev/.ci-db/home.json'),
      JSON.stringify({
        version: 1,
        dataset: 'lite-home',
        summary: { slug: 'home', posts: 4, changelogs: 3 },
      }),
    )
    assert.equal(run('produce', 'dev').status, 0)
    assert.equal(run('restore-empty', 'dev').status, 0)
    const restored = JSON.parse(
      readFileSync(join(root, 'backend/api/_build/dev/.ci-db/restored-dev.json')),
    )
    assert.equal(restored.database, 'groupher_e2e_123')
    assert.equal(restored.home, null)
    assert.notEqual(run('produce', 'prod').status, 0)
    assert.notEqual(run('produce', 'test', { GITHUB_ACTIONS: 'false' }).status, 0)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
