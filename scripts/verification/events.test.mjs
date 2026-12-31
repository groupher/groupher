import { test, expect, beforeEach, afterEach } from 'bun:test'
import {
  mkdtempSync,
  rmSync,
  appendFileSync,
  readFileSync,
  writeFileSync,
  symlinkSync,
  linkSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { appendEvent, readEvents } from './events.mjs'

const bind = {
  workspaceId: 'workspace',
  verificationId: 'run',
  attempt: 1,
  baseCommit: 'a'.repeat(40),
  candidateCommit: 'b'.repeat(40),
  workspaceDigest: 'c'.repeat(64),
  planDigest: 'd'.repeat(64),
}
let root, streams
beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'events-'))
  streams = ['a', 'b'].map((producerId) => ({ producerId, path: join(root, producerId) }))
})
afterEach(() => rmSync(root, { recursive: true, force: true }))

function add(index, sequence, fields = {}) {
  const { producerId, path } = streams[index]
  appendEvent(path, {
    ...bind,
    producerId,
    sequence,
    at: 100,
    phase: 'progress',
    completed: sequence,
    planned: 5,
    ...fields,
  })
}
const read = (options) => readEvents(streams, bind, { now: 100, ...options })

test('独立序号、重放、乱序补齐与断线恢复', () => {
  expect(read().state).toBe('planned')
  add(0, 3)
  add(1, 1)
  add(0, 1)
  add(0, 1)
  const snapshot = read()
  expect(snapshot.watermarks).toEqual({ a: 1, b: 1 })
  expect(snapshot.events.length).toBe(3)
  expect(snapshot.gaps).toEqual([{ producerId: 'a', from: 2, to: 2 }])
  expect(snapshot.state).toBe('unknown')
  add(1, 2)
  const delta = read({ cursor: snapshot.cursor })
  expect(delta.events).toEqual([expect.objectContaining({ producerId: 'b', sequence: 2 })])
  add(0, 2)
  const restored = read({ cursor: delta.cursor })
  expect(restored.incremental).toBe(false)
  expect(restored.watermarks).toEqual({ a: 3, b: 2 })
  expect(restored.state).toBe('running')
})

test('半行等待补齐，拒绝追加到损坏尾部和篡改记录', () => {
  add(0, 1)
  const { path } = streams[0]
  const content = readFileSync(path)
  appendFileSync(path, content.subarray(0, 10))
  expect(read().events.length).toBe(1)
  expect(() => add(0, 2)).toThrow()
  appendFileSync(path, content.subarray(10))
  expect(read().events.length).toBe(1)
  writeFileSync(path, content.toString().replace('progress', 'heartbeat'))
  expect(() => read()).toThrow()
})

test('同键异值、跨轮和异流不能确认进度', () => {
  add(0, 1)
  add(0, 2)
  add(0, 2, { completed: 1 })
  add(1, 1, { attempt: 2 })
  add(1, 1, { producerId: 'a' })
  const result = read()
  expect(result.watermarks).toEqual({ a: 1, b: 0 })
  expect(result.conflicts.map((item) => item.reason)).toEqual(['duplicate', 'identity', 'identity'])
  expect(result.state).toBe('unknown')
  expect(read({ sealed: true }).state).toBe('finished')
})

test('心跳续期、失联、终态与导入来源', () => {
  add(0, 1, { phase: 'start' })
  expect(read({ now: 140, timeoutMs: 30 }).timedOut).toEqual(['a'])
  add(0, 2, { at: 135, completed: 1, phase: 'heartbeat' })
  expect(read({ now: 140, timeoutMs: 30 }).state).toBe('running')
  expect(read({ source: 'import', now: 500000 }).timedOut).toEqual([])
  expect(read({ source: 'import' }).state).toBe('unknown')
  add(0, 3, { phase: 'finish' })
  add(1, 1, { phase: 'finish' })
  expect(read({ now: 500000 }).state).toBe('finished')
  add(0, 4)
  expect(read().state).toBe('unknown')
  expect(read({ sealed: true }).state).toBe('finished')
})

test('游标绑定、越界和过期', () => {
  add(0, 1)
  const { cursor } = read()
  expect(read({ cursor }).events).toEqual([])
  expect(() => read({ cursor, query: 'other' })).toThrow()
  expect(() => readEvents(streams, { ...bind, attempt: 2 }, { cursor })).toThrow()
  expect(() => read({ cursor: { ...cursor, positions: [] } })).toThrow()
  expect(read({ cursor, now: 400000 }).incremental).toBe(false)
  writeFileSync(streams[0].path, '')
  expect(() => read({ cursor })).toThrow()
})

test('拒绝链接、超限与未知字段泄露', () => {
  add(0, 1, { raw: 'secret' })
  expect(readFileSync(streams[0].path, 'utf8')).not.toContain('secret')
  symlinkSync(streams[0].path, streams[1].path)
  expect(() => read()).toThrow()
  expect(() => add(1, 1)).toThrow()
  const alias = join(root, 'alias')
  linkSync(streams[0].path, alias)
  expect(() => add(0, 2)).toThrow()
  expect(() => appendEvent(root, read)).toThrow()
  const oversized = streams[1].path
  rmSync(oversized)
  writeFileSync(oversized, Buffer.alloc(8 * 1024 * 1024 + 1))
  expect(() => add(1, 2)).toThrow()
  expect(() => readEvents([streams[1]], bind)).toThrow()
})

test('64 位提交与封存取消状态', () => {
  const version = { ...bind, baseCommit: 'e'.repeat(64), candidateCommit: 'f'.repeat(64) }
  add(0, 1, version)
  const { cursor } = readEvents(streams, version)
  add(0, 2, version)
  const result = readEvents(streams, version, { cursor, sealed: true, sealedState: 'cancelled' })
  expect(result.state).toBe('cancelled')
  expect(result.events.length).toBe(1)
})
