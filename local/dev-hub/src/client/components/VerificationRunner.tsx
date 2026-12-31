import type { VerificationDetail } from '@shared/verification'

import { label, outcome } from './verification-detail'
import { VerificationShard } from './VerificationShard'

const names: Record<string, string> = {
  compile: '编译',
  exunit: 'ExUnit',
  vitest: 'Vitest',
  system: 'System',
  sql: 'SQL',
  e2e: 'E2E',
  ssr: 'SSR',
  bundle: 'Bundle',
  load: 'Load',
}
const colors: Record<string, string> = {
  passed: 'text-success-foreground',
  failed: 'text-destructive-foreground',
  incomplete: 'text-warning-foreground',
}

/** 每个执行器独立展示计划分母、终局通过率和活动事件。 */
export function VerificationRunner({
  detail,
  runner,
}: {
  detail: VerificationDetail
  runner: string
}) {
  const { snapshot } = detail
  const group = snapshot.runners.find((r) => r.runner === runner)
  const exclusions = snapshot.notApplicable.filter((r) => r.runner === runner)
  const name = names[runner] ?? runner
  if (!group)
    return (
      <p className='bg-secondary/50 text-secondary-foreground rounded-lg px-4 py-2'>
        {name} · {exclusions.map((r) => label(r.reason)).join(' · ')}
      </p>
    )
  const results = group.producers.map((p) => outcome(snapshot, p))
  const unknown = results.some((r) => r.uncertain)
  const passed = results.reduce((sum, r) => sum + r.passed, 0)
  const failures = results.reduce((sum, r) => sum + r.failures, 0)
  const completed = passed + failures
  const { planned, accepted } = group.counts
  const events = snapshot.activity.progress.filter((e) =>
    group.producers.some((p) => p.producerId === e.producerId),
  )
  const active = events.filter(
    (e) => e.phase !== 'finish' && !snapshot.activity.timedOut.includes(e.producerId),
  )
  const issues = snapshot.reasons.filter((issue) =>
    group.producers.some((p) => p.producerId === issue.producerId),
  )
  const blocked = issues.some((issue) => issue.code === 'blocked')
  const missing = new Set(
    issues.filter((issue) => issue.code === 'missing-report').map((issue) => issue.producerId),
  )
  const visibleEvents = events.filter(
    (event) => missing.has(event.producerId) || active.includes(event),
  )
  let status = label(group.verdict)
  if (group.verdict === 'incomplete') {
    if (snapshot.activity.timedOut.some((id) => group.producers.some((p) => p.producerId === id)))
      status = '失联，结果未知'
    else if (snapshot.state === 'running' && active.length) status = '运行中'
    else if (blocked) status = '阻塞'
    else if (
      snapshot.state === 'planned' ||
      (snapshot.state === 'running' && !events.length && missing.size)
    )
      status = '已计划，未执行'
    else if (missing.size) status = '缺报告'
  }
  const compile = runner === 'compile' ? snapshot.timeline?.metrics.compile : undefined
  return (
    <details className='border-border bg-card min-w-0 rounded-xl border'>
      <summary className='cursor-pointer px-4 py-3'>
        <span className='ml-1 font-medium'>{name}</span>
        <span className={'ml-3 text-xs ' + (colors[group.verdict] ?? 'text-secondary-foreground')}>
          {status}
        </span>
        <div className='mt-2 grid gap-2 text-xs tabular-nums'>
          <div className='flex flex-wrap gap-x-4 gap-y-1'>
            {unknown ? (
              <span>完成率与通过率未知 · 计划 {planned}</span>
            ) : planned === 0 ? (
              <span>完成率未知 · 空计划</span>
            ) : (
              <>
                <span>
                  完成 {completed} / {planned}
                </span>
                <span>通过 {completed ? passed + ' / ' + completed : '未知 · 无终局结果'}</span>
                <span className={failures ? 'text-destructive-foreground' : ''}>
                  失败 {failures}
                </span>
                <span>
                  核销 {accepted} / {planned}
                </span>
              </>
            )}
          </div>
          {!unknown && planned > 0 && (
            <div
              className='bg-secondary flex h-1.5 overflow-hidden rounded-full'
              aria-hidden='true'
            >
              <div className='bg-success' style={{ width: (passed / planned) * 100 + '%' }} />
              <div className='bg-destructive' style={{ width: (failures / planned) * 100 + '%' }} />
            </div>
          )}
          {visibleEvents.map((event) => (
            <p className='text-info-foreground' key={event.producerId}>
              {event.producerId} ·{' '}
              {snapshot.activity.timedOut.includes(event.producerId)
                ? '心跳超时'
                : label(event.phase)}{' '}
              · 事件进度 {event.completed} / {event.planned}
            </p>
          ))}
          {compile && (
            <p>
              重编译 {compile.compiledFiles} 个文件 · 根 Schema {compile.rootSchema} · CMS Spec{' '}
              {compile.cmsSpec}
            </p>
          )}
          {exclusions.map((r) => (
            <p className='text-secondary-foreground' key={r.reason}>
              {label(r.reason)}
            </p>
          ))}
        </div>
      </summary>
      {group.producers.map((producer) => (
        <VerificationShard key={producer.producerId} detail={detail} producer={producer} />
      ))}
    </details>
  )
}
