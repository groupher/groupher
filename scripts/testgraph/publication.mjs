import { join } from 'node:path'
import { openStore } from '../verification/store.mjs'
import { publishAttempt } from '../verification/snapshot.mjs'
import { digest } from '../verification/plan.mjs'
import { key } from './archive.mjs'

function failure(row) {
  const id = 'failure-' + digest(key(row))
  const { actual, expected } = row.assertion ?? {}
  return typeof actual === 'boolean' && expected === !actual
    ? id + '-' + expected + '-' + actual
    : id
}

// 只向 V3 写原生身份摘要。共享读面发生故障时不重复启动 runner。
/** 创建 V3 验证尝试并发布原生身份进度与结果；读面故障不触发重复执行。 */
export function publication(root, plan, workspace, startedAt = Date.now()) {
  const store = openStore(join(root, '.playwright', 'verification'), { autoCollect: true })
  const bind = store.create(plan, { initiator: 'cli', label: '验证' })
  const [{ producerId, runner, side, shard, native, items }] = plan.producers
  const expected = new Set(items.map((item) => item.key))
  const seen = new Set()
  let sequence = 0,
    firstFeedbackMs = null,
    firstFailure
  function progress(rows, phase = 'progress') {
    let errorRef
    for (const row of rows) {
      const id = key(row)
      if (!expected.has(id) || seen.has(id)) continue
      seen.add(id)
      if (firstFeedbackMs === null) firstFeedbackMs = Math.max(0, Date.now() - startedAt)
      if (row.status === 'failed' && !firstFailure) firstFailure = errorRef = failure(row)
    }
    store.append(bind, {
      ...bind,
      producerId,
      planned: items.length,
      completed: seen.size,
      phase,
      at: Date.now(),
      sequence: ++sequence,
      ...(errorRef ? { errorRef } : {}),
    })
  }
  progress([], 'start')
  return {
    bind,
    progress,
    finish(rows, exitCode, valid, cacheIssue) {
      progress(rows, 'finish')
      const records = rows.map((row) => ({
        key: key(row),
        status: row.status,
        retry: 0,
        durationMs: (row.durationUs ?? 0) / 1000,
        steps: [],
        sampleValid: true,
        ...(row.status === 'failed' ? { errorRef: failure(row) } : {}),
      }))
      return publishAttempt(store, bind, {
        reports: [
          {
            ...bind,
            producerId,
            runner,
            side,
            shard,
            native,
            records,
            exitCode,
            status: cacheIssue && exitCode === 0 ? 'blocked' : 'finished',
            ...(cacheIssue ? { reason: cacheIssue } : {}),
            cleanup: 'passed',
            artifactDigest: digest(records),
          },
        ],
        observations: [{ producerId, version: workspace, coverage: 'monitored', changed: !valid }],
        state: 'finished',
        current: workspace,
        timeline: { startedAt, wallMs: Date.now() - startedAt, firstFeedbackMs },
      })
    },
  }
}
