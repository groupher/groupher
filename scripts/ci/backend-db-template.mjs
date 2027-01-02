// 干净迁移模板和Browser业务快照分开；每个消费者独立恢复，绝不共享可写连接。
import { execFileSync } from 'node:child_process'
import { produceSnapshot, restoreSnapshot, homeInventorySQL } from './backend-db-snapshot.mjs'
import { resolve } from 'node:path'

import { databaseInputs } from './backend-sql-template.mjs'
const [mode, environment, container, database] = process.argv.slice(2)
if (process.env.GITHUB_ACTIONS !== 'true' || !['dev', 'test'].includes(environment))
  throw Error('clean migration templates require isolated Actions dev/test')
if (!/^(?:groupher-postgres|scenarios-db|backend-template)$/.test(container || ''))
  throw Error('unrecognized isolated PostgreSQL container')
if (
  !/^(?:groupher_compilation_(?:dev|test)|groupher_ci_(?:db|javascript)_[1-9]\d*_test|groupher_e2e_\d+)$/.test(
    database || '',
  )
)
  throw Error('unrecognized isolated template database')
if (
  mode !== 'produce' &&
  (environment === 'dev'
    ? database !== `groupher_e2e_${process.env.GITHUB_RUN_ID}`
    : !/^groupher_ci_(?:db|javascript)_[1-9]\d*_test$/.test(database))
)
  throw Error('template database purpose or run mismatch')
const profile = process.argv[6] || environment
if (![environment, 'browser'].includes(profile) || (profile === 'browser' && environment !== 'dev'))
  throw Error('invalid snapshot profile')
const directory = resolve(`backend/api/_build/${environment}/.ci-db`)
const docker = (...args) =>
  execFileSync('docker', ['exec', container, ...args], { maxBuffer: 64 * 1024 * 1024 })
const execution = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
const postgresIdentity = () =>
  docker(
    'psql',
    '-X',
    '-At',
    '-v',
    'ON_ERROR_STOP=1',
    '-U',
    'postgres',
    '-d',
    'postgres',
    '-c',
    "SELECT current_setting('server_version_num') || ':' || COALESCE((SELECT default_version FROM pg_available_extensions WHERE name='roaringbitmap'), 'missing')",
  )
    .toString()
    .trim()
const identity = {
  environment, execution, run: process.env.GITHUB_RUN_ID,
  attempt: Number(process.env.GITHUB_RUN_ATTEMPT || 1),
  postgres: postgresIdentity(), inputs: databaseInputs('.', profile === 'browser' ? 'browser' : 'migration'),
}
const query = (sql, target = database) => docker('psql', '-X', '-At', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', target, '-c', sql).toString().trim()
const driver = {
  identity: () => JSON.parse(query("SELECT json_build_object('database', datname, 'oid', oid)::text FROM pg_database WHERE datname=current_database()")),
  isClean: () => query('SELECT count(*) FROM cms.communities') === '0',
  inventory: () => JSON.parse(query(homeInventorySQL)),
  dump: () => docker('pg_dump', '-U', 'postgres', '--format=custom', '--no-owner', database),
  roles: () => docker('pg_dumpall', '-U', 'postgres', '--roles-only', '--no-role-passwords').toString().split('\n').filter(line =>
    /^(?:CREATE ROLE cms_ticket_write;|ALTER ROLE cms_ticket_write WITH [A-Z ]+;|GRANT cms_ticket_write TO postgres(?: GRANTED BY postgres)?;)$/.test(line)).join('\n'),
  create: () => docker('createdb', '-U', 'postgres', database),
  objectCount: () => Number(query("SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname NOT LIKE 'pg_%' AND n.nspname <> 'information_schema'")),
  restoreRoles: roles => execFileSync('docker', ['exec', '-i', container, 'psql', '-X', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'postgres'], { input: roles, stdio: ['pipe','inherit','inherit'] }),
  restore: bytes => execFileSync('docker', ['exec', '-i', container, 'pg_restore', '-U', 'postgres', '--exit-on-error', '--no-owner', '--dbname', database], { input: bytes, stdio: ['pipe','inherit','inherit'] }),
}
if (mode === 'produce') {
  if (container !== 'backend-template' || database !== `groupher_compilation_${environment}`)
    throw Error('template producer must use its fresh isolated database')
  console.log(JSON.stringify(produceSnapshot({ directory, profile, identity, driver })))
} else if (['restore', 'restore-empty'].includes(mode)) {
  console.log(JSON.stringify(restoreSnapshot({ directory, profile, identity, database, driver, existingEmpty: mode === 'restore-empty' })))
} else throw Error('expected produce or restore')
