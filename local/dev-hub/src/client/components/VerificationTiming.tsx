import type { VerificationTimeline } from '@shared/verification'

import { duration } from './verification-detail'

/** 展示墙钟里程碑与可并发的阶段区间。 */
export function VerificationTiming({ timeline }: { timeline?: VerificationTimeline }) {
  if (!timeline) return <p className='text-secondary-foreground'>耗时未知 · 缺少时间线</p>
  const { metrics, windows } = timeline
  const { exunit, sql, vitest } = metrics
  const milestones = {
    首次反馈: timeline.firstFeedbackMs,
    回归完成: timeline.regressionMs,
    验收完成: timeline.acceptanceMs,
    清理结束: timeline.cleanupMs,
  }
  const scale = Math.max(1, timeline.wallMs ?? 0, ...Object.values(windows).map(([, end]) => end))
  return (
    <section className='grid min-w-0 gap-2'>
      <h3 className='font-semibold'>耗时</h3>
      <dl className='grid grid-cols-2 gap-2 sm:grid-cols-4'>
        {Object.entries(milestones).map(([name, ms]) => (
          <div key={name} className='bg-secondary/50 rounded-lg p-3'>
            <dt className='text-secondary-foreground text-xs'>{name}</dt>
            <dd className='mt-1 font-medium tabular-nums'>{duration(ms)}</dd>
          </div>
        ))}
      </dl>
      <details className='border-border bg-card rounded-xl border p-4 text-xs'>
        <summary className='cursor-pointer font-medium'>阶段耗时与时间窗</summary>
        <div className='mt-3 grid gap-2 tabular-nums'>
          {exunit && (
            <p>
              ExUnit {duration(exunit.durationMs)} · Mix 启动 {duration(exunit.mixStartupMs)} · 加载{' '}
              {duration(exunit.loadMs)} · 套件 {duration(exunit.suiteMs)} · 同步{' '}
              {duration(exunit.syncMs)} · 异步 {duration(exunit.asyncMs)}
            </p>
          )}
          {sql && (
            <p>
              SQL {duration(sql.durationMs)} · 查询 {sql.sqlCount} 次 · 清理{' '}
              {duration(sql.cleanupMs)}
            </p>
          )}
          {vitest && <p>Vitest {duration(vitest.durationMs)}</p>}
          {Object.entries(windows)
            .sort((a, b) => a[1][0] - b[1][0])
            .map(([name, [start, end]]) => (
              <div key={name} className='grid gap-1'>
                <div className='flex flex-wrap justify-between gap-x-2'>
                  <span>{name}</span>
                  <span>
                    {duration(start)} – {duration(end)} · {duration(end - start)}
                  </span>
                </div>
                <div className='bg-secondary h-1.5 rounded-full' aria-hidden='true'>
                  <div
                    className='bg-primary h-full rounded-full'
                    style={{
                      marginLeft: (start / scale) * 100 + '%',
                      width: ((end - start) / scale) * 100 + '%',
                    }}
                  />
                </div>
              </div>
            ))}
          {!Object.keys(windows).length && <p>阶段区间未知</p>}
        </div>
      </details>
    </section>
  )
}
