import { execFileSync, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'

// 同一 runner、同一 PostgreSQL 容器内，只复制刚迁移完成、尚未执行测量的空业务库。
// 包含应用源码，避免迁移通过 helper 间接引用实现时错误复用。
/** 为同机空库克隆计算迁移、编译 helper、配置与工具链的完整输入身份。 */
export function databaseInputs(root, profile = 'migration') {
  if (!['migration', 'browser'].includes(profile)) throw Error('invalid database input profile')
  const paths = execFileSync(
    'git',
    [
      '-C',
      root,
      'ls-files',
      '--cached',
      '--others',
      '--exclude-standard',
      '-z',
      '--',
      'backend/api/priv',
      'backend/api/dev',
      'backend/api/lib',
      'backend/api/config',
      'backend/api/scripts',
      'backend/api/test',
      'backend/api/mix.exs',
      'backend/api/mix.lock',
      'backend/api/.tool-versions',
      'ops/postgres',
      'scripts/ci/postgres-image.sh',
    ],
    { encoding: 'utf8' },
  )
    .split('\0')
    .filter((path) => path && (!path.startsWith('backend/api/test/') || path.endsWith('.ex')))
    .sort()
  const hash = createHash('sha256')
  for (const path of paths)
    hash
      .update(path)
      .update('\0')
      .update(readFileSync(join(root, path)))
      .update('\0')
  // Browser工具不会被干净迁移或SQL克隆执行；业务快照保留完整工具身份。
  for (const path of profile === 'browser'
    ? [
        'scripts/ci/backend-home-fixture.exs',
        'scripts/ci/backend-db-snapshot.mjs',
        'scripts/ci/home-observation.mjs',
        'scripts/ci/backend-browser-snapshot-local.mjs',
        'scripts/ci/backend-browser-ownership.exs',
      ]
    : [])
    if (existsSync(join(root, path)))
      hash
        .update(path)
        .update('\0')
        .update(readFileSync(join(root, path)))
        .update('\0')
  return hash.digest('hex')
}
if (process.argv[1]?.endsWith('backend-sql-template.mjs')) {
  const mode = process.argv[2]
  if (
    process.env.GITHUB_ACTIONS !== 'true' ||
    process.env.SCENARIO_SQL_DB_PROFILE !== 'postgres-docker-ci'
  )
    throw Error('SQL migration template requires the isolated CI PostgreSQL profile')
  const marker = '.playwright/scenarios/sql-ci/database-template.json'
  if (mode === 'clone') {
    const baseline = databaseInputs('.scenario-baseline')
    const candidate = databaseInputs('.')
    let reused = false
    if (baseline === candidate) {
      // 容器内的 postgres 用户拥有建库权限；createdb 原子复制且拒绝覆盖现有库。
      const result = spawnSync(
        'docker',
        [
          'exec',
          'scenario-postgres',
          'createdb',
          '-U',
          'postgres',
          '--template=groupher_scenario_sql_baseline',
          'groupher_scenario_sql_candidate',
        ],
        { stdio: 'inherit' },
      )
      if (result.status !== 0)
        throw Error(
          `clean SQL template clone failed (${result.status ?? result.signal}); refusing to hide database errors`,
        )
      reused = true
    }
    writeFileSync(
      marker,
      JSON.stringify({
        baseline,
        candidate,
        reused,
        source: 'fresh-migrated-unmeasured-baseline',
        postgres: 'same-runner-same-container',
        at: new Date().toISOString(),
      }),
    )
    console.log(
      reused
        ? 'Reused matching clean migration template into isolated candidate database.'
        : 'Database inputs differ; candidate migrates independently.',
    )
  } else if (mode === 'candidate') {
    if (process.env.TEST_DB_NAME !== 'groupher_scenario_sql_candidate')
      throw Error('unexpected candidate database identity')
    // 即使克隆成功也执行原生 create/migrate，独立确认不存在待应用迁移。
    if (existsSync(marker)) console.log(readFileSync(marker, 'utf8'))
    for (const args of [
      ['ecto.create', '--quiet'],
      ['ecto.migrate', '--quiet'],
    ]) {
      const result = spawnSync('mix', args, {
        cwd: 'backend/api',
        stdio: 'inherit',
        env: process.env,
      })
      if (result.status !== 0) process.exit(result.status ?? 1)
    }
  } else throw Error('expected clone or candidate')
}
