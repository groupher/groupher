import { test } from '@playwright/test'

import { notificationTimeline } from '../ci/inbox-evidence'

type Diagnostic = {
  run: string
  command: string
  message?: string
  client: {
    publicationStartedAt: string
    publicationFinishedAt?: string
    firstVisibleAt?: string
    mergeStartedAt?: string
    mergeFinishedAt?: string
  }
}

const pending = new WeakMap<object, Diagnostic[]>()

/** 注册当前用例的命令，诊断读取推迟到夹具清理前，避免干扰通知等待。 */
export function recordNotification(run: string, command: string): Diagnostic {
  const info = test.info()
  const diagnostic: Diagnostic = {
    run,
    command,
    client: { publicationStartedAt: new Date().toISOString() },
  }
  pending.set(info, [...(pending.get(info) ?? []), diagnostic])
  return diagnostic
}

/** 仅执行一次有界数据库快照；诊断缺失不会覆盖原业务断言结果。 */
export async function flushNotifications() {
  const info = test.info()
  const records = pending.get(info) ?? []
  pending.delete(info)
  for (const record of records) {
    const startedAt = new Date().toISOString()
    const started = performance.now()
    const evidence = await notificationTimeline(record.run, record.command, record.message)
    await info.attach('scenario.observation', {
      contentType: 'application/json',
      body: JSON.stringify({
        stage: 'diagnostic.notification-timeline',
        durationMs: Math.round(performance.now() - started),
        client: record.client,
        diagnostic: {
          startedAt,
          finishedAt: new Date().toISOString(),
          durationMs: Math.round(performance.now() - started),
        },
        evidence,
      }),
    })
  }
}
