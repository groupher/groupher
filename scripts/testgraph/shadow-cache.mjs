import { randomUUID } from 'node:crypto'
import {
  closeSync,
  constants,
  fsyncSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  readdirSync,
  realpathSync,
  renameSync,
  rmdirSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { isAbsolute, join, resolve } from 'node:path'
import { digest as contentDigest } from '../verification/plan.mjs'

function digest(value) {
  try {
    return contentDigest(value)
  } catch {
    throw new Error('invalid')
  }
}

const MAX_ENTRY = 8 * 1024 * 1024
const MAX_BYTES = 64 * 1024 * 1024
const MAX_COUNT = 128
const ENTRY = /^(baseline|current)-[a-f0-9]{64}\.json$/
const ordinary = (value) => value && Object.getPrototypeOf(value) === Object.prototype
const text = (value) => typeof value === 'string' && value.length > 0
const ensure = (condition) => {
  if (!condition) throw new Error('invalid')
}
function context(root, kind, binding) {
  ensure(kind === 'baseline' || kind === 'current')
  ensure(text(root) && isAbsolute(root) && ordinary(binding))
  ensure(['api', 'version', 'analyzerDigest', 'baseCommit'].every((k) => text(binding[k])))
  ensure(
    Array.isArray(binding.targets) &&
      binding.targets.length > 0 &&
      binding.targets.every(text) &&
      new Set(binding.targets).size === binding.targets.length,
  )
  if (kind === 'current')
    ensure(
      [
        'head',
        'workspaceDigest',
        'candidateCommit',
        'snapshotFilesDigest',
        'changedDigest',
        'nativeInventoryDigest',
      ].every((k) => text(binding[k])),
    )
  ensure(isAbsolute(binding.api) && resolve(binding.api) === join(resolve(root), 'backend/api'))
  const canonicalRoot = realpathSync(root)
  ensure(lstatSync(canonicalRoot).isDirectory())
  const environment = {
    root: canonicalRoot,
    node: process.version,
    platform: process.platform,
    arch: process.arch,
    execPath: process.execPath,
    variables: digest(
      Object.fromEntries(
        [
          'PATH',
          'ERL_FLAGS',
          'ELIXIR_ERL_OPTIONS',
          'ERL_AFLAGS',
          'LANG',
          'LC_ALL',
          'MIX_ENV',
          'MIX_TARGET',
        ].map((name) => [name, process.env[name] ?? null]),
      ),
    ),
  }
  // digest 拒绝 undefined、非 JSON 原型与非有限数字。
  const identity = { schema: 1, kind, binding, environment }
  const key = digest(identity)
  return {
    canonicalRoot,
    identity,
    key,
    directory: join(canonicalRoot, '.playwright/testgraph/shadow-cache'),
  }
}
function directory(ctx, create) {
  let current = ctx.canonicalRoot
  for (const name of ['.playwright', 'testgraph', 'shadow-cache']) {
    current = join(current, name)
    if (create) {
      try {
        mkdirSync(current, { mode: 0o700 })
      } catch (error) {
        if (error.code !== 'EEXIST') throw error
      }
    }
    const stat = lstatSync(current)
    ensure(stat.isDirectory() && !stat.isSymbolicLink())
  }
}
function validValue(kind, value) {
  ensure(ordinary(value) && ordinary(value.report))
  ensure(ordinary(value.report.results))
  if (kind === 'baseline') ensure(text(value.archiveDigest))
  digest(value)
}
function syncDir(path) {
  const fd = openSync(path, 'r')
  try {
    fsyncSync(fd)
  } finally {
    closeSync(fd)
  }
}
const failure = (error) => (error.message === 'invalid' ? 'invalid' : 'unavailable')

/** 按环境、分析器和输入绑定读取本地影子缓存；未命中或失效时不返回预测内容。 */
export function readShadowCache(root, kind, binding) {
  try {
    const ctx = context(root, kind, binding)
    directory(ctx, false)
    const lock = join(ctx.directory, '.lock')
    if (lstatSync(lock, { throwIfNoEntry: false })) return { state: 'unavailable', value: null }
    const path = join(ctx.directory, `${kind}-${ctx.key}.json`)
    const stat = lstatSync(path)
    ensure(stat.isFile() && !stat.isSymbolicLink() && stat.size <= MAX_ENTRY)
    const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW)
    let envelope
    try {
      envelope = JSON.parse(readFileSync(fd, 'utf8'))
    } catch (error) {
      if (error instanceof SyntaxError) throw new Error('invalid')
      throw error
    } finally {
      closeSync(fd)
    }
    ensure(
      ordinary(envelope) && ordinary(envelope.data) && envelope.checksum === digest(envelope.data),
    )
    ensure(
      ordinary(envelope.data.identity) && digest(envelope.data.identity) === digest(ctx.identity),
    )
    validValue(kind, envelope.data.value)
    if (lstatSync(lock, { throwIfNoEntry: false })) return { state: 'unavailable', value: null }
    return { state: 'hit', value: envelope.data.value }
  } catch (error) {
    return { state: error.code === 'ENOENT' ? 'miss' : failure(error), value: null }
  }
}

/** 在容量限制和独占锁保护下原子写入已核对的影子内容，不触碰原生缓存。 */
export function writeShadowCache(root, kind, binding, value) {
  let ctx,
    locked = false,
    temporary
  try {
    ctx = context(root, kind, binding)
    validValue(kind, value)
    const data = { identity: ctx.identity, value }
    const serialized = JSON.stringify({ data, checksum: digest(data) })
    ensure(Buffer.byteLength(serialized) <= MAX_ENTRY)
    directory(ctx, true)
    mkdirSync(join(ctx.directory, '.lock'), { mode: 0o700 })
    locked = true
    const target = `${kind}-${ctx.key}.json`
    const entries = []
    let unknownBytes = 0
    for (const name of readdirSync(ctx.directory)) {
      const stat = lstatSync(join(ctx.directory, name))
      if (ENTRY.test(name)) {
        ensure(stat.isFile() && !stat.isSymbolicLink())
        if (name !== target) entries.push({ name, bytes: stat.size, time: stat.mtimeMs })
      } else if (stat.isFile()) unknownBytes += stat.size
    }
    entries.sort((a, b) => a.time - b.time || a.name.localeCompare(b.name))
    let bytes =
      entries.reduce((sum, entry) => sum + entry.bytes, unknownBytes) +
      Buffer.byteLength(serialized)
    ensure(unknownBytes + Buffer.byteLength(serialized) <= MAX_BYTES)
    while (entries.length >= MAX_COUNT || bytes > MAX_BYTES) {
      const oldest = entries.shift()
      ensure(oldest)
      unlinkSync(join(ctx.directory, oldest.name))
      bytes -= oldest.bytes
    }
    temporary = join(ctx.directory, `.write-${randomUUID()}.tmp`)
    const fd = openSync(temporary, 'wx', 0o600)
    try {
      writeFileSync(fd, serialized)
      fsyncSync(fd)
    } finally {
      closeSync(fd)
    }
    renameSync(temporary, join(ctx.directory, target))
    temporary = null
    syncDir(ctx.directory)
    return 'written'
  } catch (error) {
    return failure(error)
  } finally {
    if (temporary) {
      try {
        unlinkSync(temporary)
      } catch {}
    }
    if (locked) {
      try {
        rmdirSync(join(ctx.directory, '.lock'))
      } catch {}
    }
  }
}
