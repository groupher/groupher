import { createHash } from 'node:crypto'
import { lstatSync, readFileSync, readdirSync } from 'node:fs'
import { join, isAbsolute, relative } from 'node:path'
import { digest } from '../verification/plan.mjs'
import { nativeKey } from '../verification/native.mjs'

/** 将 API 相对路径的 ExUnit 行转换为共享原生测试身份。 */
export const key = (row) => nativeKey('exunit', { ...row, file: 'backend/api/' + row.file })
/** 与原生 Mix 共用的测试路径范围，排除归档实验。 */
export const testPath = (path) =>
  /^(test|dev\/seed\/(cases\/)?__test__)\/.+_test\.exs$/.test(path) &&
  !path.startsWith('test/performance/interaction_a0/')

// 与 API 的 Mix test_paths 和 test_load_filters 对账，任何差集均禁用分批。
/** 扫描 API 输入摘要和原生测试文件，供发现缓存绑定及漂移核对使用。 */
export function scan(api) {
  const files = {}
  function visit(path) {
    const absolute = join(api, path)
    const stat = lstatSync(absolute)
    if (stat.isDirectory()) {
      for (const name of readdirSync(absolute).sort()) visit(join(path, name))
    } else {
      if (!stat.isFile()) throw new Error('unsupported-input')
      files[path] = createHash('sha256').update(readFileSync(absolute)).digest('hex')
    }
  }
  for (const path of [
    'lib',
    'test',
    'dev',
    'config',
    'priv',
    'scripts',
    'mix.exs',
    'mix.lock',
    '.tool-versions',
  ])
    visit(path)
  const tests = Object.keys(files).filter(testPath).sort()
  if (!tests.length) throw new Error('empty-inventory')
  const shared = Object.entries(files).filter(([path]) => !testPath(path))
  return { files, tests, shared: digest(shared), head: digest(files) }
}

/** 核对测试身份唯一性和文件完整性；缺失、重复或参数化身份均拒绝。 */
export function inventory(rows, files) {
  const known = new Set(files)
  const seen = new Set()
  const found = new Set()
  for (const row of rows) {
    const id = key(row)
    if (!known.has(row.file) || seen.has(id) || row.params != null)
      throw new Error('invalid-identity')
    seen.add(id)
    found.add(row.file)
  }
  if (found.size !== known.size) throw new Error('file-mismatch')
  return seen
}

/** 校验发现缓存的摘要、工具版本和完整清单，失效时返回重建原因。 */
export function unpack(raw, version) {
  if (!raw) return { reason: 'cold' }
  try {
    const { data, checksum } = JSON.parse(raw)
    if (checksum !== digest(data)) throw new Error()
    if (data.version !== version) return { reason: 'version' }
    inventory(data.rows, Object.keys(data.hashes))
    return { data }
  } catch {
    return { reason: 'polluted' }
  }
}

/** 为发现缓存内容附加确定性摘要并序列化。 */
export function pack(data) {
  return JSON.stringify({ data, checksum: digest(data) })
}

// 只缓存原生发现身份和排序提示。未完整核销的运行不能替换发现清单。
/** 复用未变测试身份，按文件刷新发现；共享输入变化或删除时重建完整清单。 */
export function refresh(snapshot, version, cached, discover) {
  const { files, tests, shared } = snapshot
  const old = cached.data
  const hashes = Object.fromEntries(tests.map((file) => [file, files[file]]))
  const rebuild =
    !old || old.shared !== shared || Object.keys(old.hashes).some((file) => !hashes[file])
  const changed = rebuild ? tests : tests.filter((file) => hashes[file] !== old.hashes[file])
  const dirty = new Set(changed)
  const kept = rebuild ? [] : old.rows.filter((row) => !dirty.has(row.file))
  const fresh = changed.length ? discover(rebuild ? [] : changed) : []
  inventory(fresh, changed)
  const rows = [
    ...kept,
    ...fresh.map(({ file, module, name, status }) => ({
      file,
      module,
      name,
      status,
    })),
  ]
  inventory(rows, tests)
  return {
    data: { version, hashes, shared, rows },
    mode: rebuild ? (cached.reason ?? 'rebuild') : changed.length ? 'incremental' : 'hot',
    refreshed: changed.length,
    dirty: changed,
  }
}

// 历史失败仅决定顺序，文件内容变化后不迁移。同名测试必须匹配整个原生身份。
/** 合并历史失败、直接改测和正向命中提示，只调整完整验证的反馈顺序。 */
export function priorities(snapshot, rows, history, changed, hits = []) {
  const known = inventory(rows, snapshot.tests)
  const reasons = new Map()
  const mark = (file, reason) => {
    if (!reasons.has(file)) reasons.set(file, new Set())
    reasons.get(file).add(reason)
  }
  for (const row of history ?? []) {
    if (known.has(key(row)) && row.hash === snapshot.files[row.file])
      mark(row.file, 'previous-failure')
  }
  for (const row of hits) if (known.has(key(row))) mark(row.file, 'resolver-hit')
  const sources = new Set(changed.map((path) => path.replace(/^backend\/api\//, '')))
  for (const file of snapshot.tests) {
    if (sources.has(file)) mark(file, 'changed-test')
    if (sources.has(file.replace(/^test\//, 'lib/').replace(/_test\.exs$/, '.ex')))
      mark(file, 'source-test')
  }
  return [...reasons].map(([file, why]) => ({ file, reasons: [...why] }))
}

// ExUnit 事件可能在其他测试临时切换 cwd 时写出。只允许本轮 API 根下的规范路径。
/** 将同一 API 根内的绝对测试路径归一为相对路径，拒绝越界路径。 */
export function normalize(row, api) {
  if (!isAbsolute(row.file)) return row
  if (!api || !isAbsolute(api)) throw new Error('missing-api-root')
  const file = relative(api, row.file)
  if (file.startsWith('../') || join(api, file) !== row.file || !testPath(file)) {
    throw new Error('outside-api')
  }
  return { ...row, file }
}
