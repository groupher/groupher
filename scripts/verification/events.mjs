import { createHash } from 'node:crypto'
import { constants, openSync, closeSync, fstatSync, readSync, writeSync, fsyncSync } from 'node:fs'
import { isAbsolute } from 'node:path'

const maxBytes = 8 * 1024 * 1024
const maxAge = 300000
const safeId = /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/
const hash = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const validNumber = (n) => Number.isSafeInteger(n) && n >= 0

function check(condition) {
  if (!condition) throw new Error('invalid-event-stream')
}

function identity(value) {
  const {
    workspaceId,
    verificationId,
    attempt,
    baseCommit,
    candidateCommit,
    workspaceDigest,
    planDigest,
  } = value
  for (const id of [workspaceId, verificationId]) check(typeof id === 'string' && safeId.test(id))
  check(validNumber(attempt) && attempt > 0)
  for (const commit of [baseCommit, candidateCommit])
    check(typeof commit === 'string' && /^[a-f0-9]{40}(?:[a-f0-9]{24})?$/.test(commit))
  for (const digest of [workspaceDigest, planDigest])
    check(typeof digest === 'string' && /^[a-f0-9]{64}$/.test(digest))
  return {
    workspaceId,
    verificationId,
    attempt,
    baseCommit,
    candidateCommit,
    workspaceDigest,
    planDigest,
  }
}

function normalize(value) {
  const { producerId, sequence, at, phase, completed, planned, errorRef } = value
  check(typeof producerId === 'string' && safeId.test(producerId))
  check(validNumber(sequence) && sequence > 0 && validNumber(at))
  check(['start', 'progress', 'heartbeat', 'finish'].includes(phase))
  check(validNumber(completed) && validNumber(planned) && completed <= planned)
  const event = { ...identity(value), producerId, sequence, at, phase, completed, planned }
  if (errorRef !== undefined) {
    check(
      typeof errorRef === 'string' &&
        safeId.test(errorRef) &&
        !/^(?:sk-|ghp_|bearer|eyJ)/i.test(errorRef),
    )
    event.errorRef = errorRef
  }
  return event
}

function access(path, append, callback) {
  check(isAbsolute(path))
  const flags = append
    ? constants.O_RDWR | constants.O_CREAT | constants.O_APPEND
    : constants.O_RDONLY
  let fd
  try {
    fd = openSync(path, flags | constants.O_NOFOLLOW | constants.O_NONBLOCK, 0o600)
    const stat = fstatSync(fd)
    check(
      stat.isFile() &&
        stat.nlink === 1 &&
        stat.uid === process.getuid() &&
        !(stat.mode & 0o077) &&
        stat.size <= maxBytes,
    )
    return callback(fd, stat.size)
  } catch (error) {
    if (!append && fd === undefined && error.code === 'ENOENT') return []
    throw new Error(append ? 'event-save-failed' : 'invalid-event-stream')
  } finally {
    if (fd !== undefined) closeSync(fd)
  }
}

/** 单个生产者向自己的流追加一条带版本和摘要的事件，保存失败时抛错。 */
export function appendEvent(path, event, remaining = maxBytes) {
  const payload = { version: 1, event: normalize(event) }
  const line = Buffer.from(JSON.stringify({ ...payload, digest: hash(payload) }) + '\n')
  if (line.length > remaining) throw new Error('verification storage full')
  access(path, true, (fd, size) => {
    check(size + line.length <= maxBytes)
    if (size) {
      const tail = Buffer.alloc(1)
      check(readSync(fd, tail, 0, 1, size - 1) === 1 && tail[0] === 10)
    }
    check(writeSync(fd, line) === line.length)
    fsyncSync(fd)
  })
}

function readLines(path) {
  return access(path, false, (fd, size) => {
    const bytes = Buffer.alloc(size)
    check(readSync(fd, bytes, 0, size, 0) === size)
    const end = bytes.lastIndexOf(10)
    if (end < 0) return []
    const lines = new TextDecoder('utf-8', { fatal: true })
      .decode(bytes.subarray(0, end))
      .split('\n')
    return lines.map((line) => {
      const record = JSON.parse(line)
      const { version, event, digest } = record
      check(version === 1 && digest === hash({ version, event }))
      const normalized = normalize(event)
      check(line === JSON.stringify({ version, event: normalized, digest }))
      return normalized
    })
  })
}

function recover(stream, bind, conflicts, gaps) {
  const { producerId, path } = stream
  const bindingDigest = hash(bind)
  const bySequence = new Map()
  const disputed = new Set()
  for (const event of readLines(path)) {
    const { sequence } = event
    if (event.producerId !== producerId || hash(identity(event)) !== bindingDigest) {
      conflicts.push({ producerId, sequence, reason: 'identity' })
      continue
    }
    const previous = bySequence.get(sequence)
    if (!previous) bySequence.set(sequence, event)
    else if (hash(previous) !== hash(event)) disputed.add(sequence)
  }
  for (const sequence of disputed) conflicts.push({ producerId, sequence, reason: 'duplicate' })
  const events = [...bySequence.values()].sort((a, b) => a.sequence - b.sequence)
  let watermark = 0
  let last = 0
  let latest
  for (const event of events) {
    const { sequence } = event
    if (sequence > last + 1) gaps.push({ producerId, from: last + 1, to: sequence - 1 })
    last = sequence
    if (sequence !== watermark + 1 || disputed.has(sequence)) continue
    if (
      latest &&
      (latest.phase === 'finish' ||
        event.completed < latest.completed ||
        event.planned !== latest.planned)
    ) {
      conflicts.push({ producerId, sequence, reason: 'progress' })
      continue
    }
    watermark = sequence
    latest = event
  }
  return { producerId, events, watermark, last, latest }
}

function prefix(stream, last) {
  return hash(stream.events.filter((event) => event.sequence <= last))
}

function resume(cursor, scope, streams, now) {
  if (cursor === undefined || cursor === null) return false
  const { issued, positions, digest } = cursor
  check(validNumber(issued) && issued <= now && cursor.scope === scope)
  check(Array.isArray(positions) && positions.length === streams.length)
  check(digest === hash({ scope, issued, positions }))
  let reset = now - issued > maxAge
  for (const [index, stream] of streams.entries()) {
    const { producerId, last, watermark, checksum } = positions[index]
    check(producerId === stream.producerId && validNumber(last) && last <= stream.last)
    check(validNumber(watermark) && watermark <= last)
    if (checksum !== prefix(stream, last) || watermark > stream.watermark) reset = true
  }
  return !reset
}

/** 按流恢复连续进度，返回全量快照或游标后的增量。封存时只提供历史事件。 */
export function readEvents(streams, bind, options = {}) {
  const {
    now = Date.now(),
    timeoutMs = 30000,
    source = 'local',
    query = null,
    sealed = false,
    sealedState = 'finished',
  } = options
  check(validNumber(now) && validNumber(timeoutMs) && ['local', 'ci', 'import'].includes(source))
  check(typeof sealed === 'boolean' && ['finished', 'cancelled', 'unknown'].includes(sealedState))
  const ids = streams.map((stream) => stream.producerId)
  check(
    ids.every((id) => typeof id === 'string' && safeId.test(id)) &&
      new Set(ids).size === ids.length,
  )
  const binding = identity(bind)
  const scope = hash({ binding, ids, source, query, timeoutMs })
  const conflicts = []
  const gaps = []
  const recovered = streams.map((stream) => recover(stream, binding, conflicts, gaps))
  const incremental = resume(options.cursor, scope, recovered, now)
  const positions = recovered.map(({ producerId, last, watermark }, index) => ({
    producerId,
    last,
    watermark,
    checksum: prefix(recovered[index], last),
  }))
  const cursor = { scope, issued: now, positions }
  const watermarks = Object.fromEntries(
    positions.map(({ producerId, watermark }) => [producerId, watermark]),
  )
  const events = recovered.flatMap((stream, index) =>
    incremental
      ? stream.events.filter((event) => event.sequence > options.cursor.positions[index].last)
      : stream.events,
  )
  const progress = recovered.flatMap(({ latest }) => (latest ? [latest] : []))
  const timedOut =
    sealed || source !== 'local'
      ? []
      : progress
          .filter((event) => event.phase !== 'finish' && now - event.at > timeoutMs)
          .map((event) => event.producerId)
  let state = 'planned'
  if (sealed) state = sealedState
  else if (conflicts.length || gaps.length || timedOut.length) state = 'unknown'
  else if (progress.length) {
    if (progress.length === streams.length && progress.every((event) => event.phase === 'finish'))
      state = 'finished'
    else state = source === 'local' ? 'running' : 'unknown'
  }
  return {
    watermarks,
    gaps,
    conflicts,
    events,
    state,
    cursor: { ...cursor, digest: hash(cursor) },
    incremental,
    progress,
    timedOut,
    source,
    generatedAt: now,
    version: 1,
  }
}
