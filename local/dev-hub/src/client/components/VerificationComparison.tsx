import type { VerificationDetail, VerificationRow } from '@shared/verification'
import { useState } from 'react'

import { attemptKey, useVerification } from './useVerification'
import { duration } from './verification-detail'

function measures({ snapshot }: VerificationDetail) {
  const t = snapshot.timeline
  return {
    总墙钟: t?.wallMs,
    首次反馈: t?.firstFeedbackMs,
    回归完成: t?.regressionMs,
    验收完成: t?.acceptanceMs,
    实编文件: t?.metrics.compile?.compiledFiles,
    根Schema重编译: t?.metrics.compile?.rootSchema,
    同步耗时: t?.metrics.exunit?.syncMs,
    异步耗时: t?.metrics.exunit?.asyncMs,
    SQL次数: t?.metrics.sql?.sqlCount,
  }
}
function changes(a: number, b: number) {
  const delta = b - a
  return [
    delta > 0 ? '+' : '',
    Number(delta.toFixed(2)),
    a === 0 ? ' · 无百分比' : ' · ' + ((100 * delta) / a).toFixed(1) + '%',
  ].join('')
}

/** 只做两次尝试的诊断，计划和样本不足时不展示趋势或推算收益。 */
export function VerificationComparison({
  detail,
  history,
}: {
  detail: VerificationDetail
  history: VerificationRow[]
}) {
  const [base, select] = useState('')
  const candidates = history.filter(
    (row) => row.state === 'finished' && attemptKey(row) !== attemptKey(detail.row),
  )
  const result = useVerification<VerificationDetail>(base ? '/api/verifications/' + base : '', 0)
  const previous = result?.data
  const a = previous && measures(previous)
  const b = measures(detail)
  const aligned = previous && previous.snapshot.bind.planDigest === detail.snapshot.bind.planDigest
  return (
    <details className='border-border bg-card rounded-xl border p-4 text-xs'>
      <summary className='font-medium'>对照历史尝试</summary>
      <label className='my-3 block'>
        基准尝试{' '}
        <select
          className='border-border rounded border p-1'
          value={base}
          onChange={(e) => select(e.target.value)}
        >
          <option value=''>请选择</option>
          {candidates.map((row) => (
            <option key={attemptKey(row)} value={attemptKey(row)}>
              {new Date(row.startedAt).toLocaleString()} · {row.id.slice(0, 8)} / {row.attempt} ·{' '}
              {row.scope}
            </option>
          ))}
        </select>
      </label>
      {result?.failed && <p>基准不可用，正在重试</p>}
      {previous && a && !result?.failed && (
        <>
          <p className='text-secondary-foreground mb-2'>
            {aligned ? '计划一致' : '版本、环境或计划不同'} · 各 1
            次，仅用于定位，不足以判断趋势。时间单位为毫秒。
          </p>
          <div className='overflow-x-auto'>
            <table className='w-full text-left whitespace-nowrap tabular-nums'>
              <thead>
                <tr>
                  {['指标', '基准', '当前', '差值与变化'].map((name) => (
                    <th key={name}>{name}</th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {(Object.keys(b) as (keyof typeof b)[]).map((key) => {
                  const x = a[key],
                    y = b[key]
                  const format = (n?: number | null) => (n == null ? '未知' : Number(n.toFixed(2)))
                  return (
                    <tr className='border-border border-t' key={key}>
                      <td className='py-1 pr-3'>{key}</td>
                      <td>{format(x)}</td>
                      <td>{format(y)}</td>
                      <td>{x != null && y != null ? changes(x, y) : '未知'}</td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
          {detail.snapshot.runners.map((group) => {
            const before = previous.snapshot.runners.find((r) => r.runner === group.runner)
            if (!before) return <p key={group.runner}>{group.runner} · 基准未请求</p>
            const items = (g: typeof group) =>
              new Set(
                g.producers.flatMap((p) =>
                  p.executions
                    .filter((e) => e.attempts.some((t) => ['passed', 'failed'].includes(t.status)))
                    .map((e) => e.key),
                ),
              )
            const left = items(before),
              right = items(group)
            const added = [...right].filter((k) => !left.has(k)),
              removed = [...left].filter((k) => !right.has(k))
            return (
              <details key={group.runner} className='py-1 wrap-anywhere'>
                <summary>
                  {group.runner} · 计划 {before.counts.planned} → {group.counts.planned} · 核销{' '}
                  {before.counts.accepted} → {group.counts.accepted} · 执行键新增 {added.length} /
                  移除 {removed.length}
                </summary>
                {[...added.map((k) => '+ ' + k), ...removed.map((k) => '− ' + k)].map((k) => (
                  <p className='font-mono' key={k}>
                    {k}
                  </p>
                ))}
              </details>
            )
          })}
          <p>基准首次反馈 {duration(a.首次反馈)} · 索引复用和回退次数未知</p>
        </>
      )}
    </details>
  )
}
