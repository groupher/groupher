import {
  selectionEvidence,
  type VerificationDetail,
  type VerificationProducer,
} from '@shared/verification'
import { useState } from 'react'

import { duration, issueText, label } from './verification-detail'

/** 从业务 ID 或执行键定位分片内的计划、重试、步骤和采样记录。 */
export function VerificationShard({
  detail,
  producer,
}: {
  detail: VerificationDetail
  producer: VerificationProducer
}) {
  const [filter, setFilter] = useState('')
  const [slow, setSlow] = useState(false)
  const { snapshot, plan } = detail
  const { producerId, executions, targets } = producer
  const source = plan.producers.find((p) => p.producerId === producerId)
  const evidence = source && selectionEvidence(source, snapshot)
  const issues = snapshot.reasons.filter((issue) => issue.producerId === producerId)
  const event = snapshot.activity.progress.find((e) => e.producerId === producerId)
  const samples = snapshot.timeline?.metrics.sql?.sqlSamples
  const actual = new Map(executions.map((unit) => [unit.key, unit]))
  const planned = new Map<string, VerificationDetail['plan']['producers'][number]['items']>()
  const relatedByKey = new Map<string, typeof targets>()
  const issuesByKey = new Map<string, typeof issues>()
  const samplesByKey = new Map(samples?.map((sample) => [sample.key, sample]))
  for (const item of source?.items ?? []) {
    const items = planned.get(item.key) ?? []
    items.push(item)
    planned.set(item.key, items)
  }
  for (const target of targets) {
    const related = relatedByKey.get(target.key) ?? []
    related.push(target)
    relatedByKey.set(target.key, related)
  }
  for (const issue of issues) {
    if (!issue.key) continue
    const gaps = issuesByKey.get(issue.key) ?? []
    gaps.push(issue)
    issuesByKey.set(issue.key, gaps)
  }
  const ambiguous = new Set(evidence?.ambiguous)
  const keys = [...new Set([...planned.keys(), ...actual.keys()])]
  const query = filter.trim().toLowerCase()
  const matches = keys.filter(
    (key) =>
      key.toLowerCase().includes(query) ||
      relatedByKey.get(key)?.some((t) => t.id.toLowerCase().includes(query)),
  )
  if (slow) {
    const elapsed = (key: string) => actual.get(key)?.attempts.at(-1)?.durationMs ?? -1
    matches.sort((a, b) => elapsed(b) - elapsed(a))
  }
  const native = source?.native
  return (
    <section className='border-border grid min-w-0 gap-3 border-t p-4 text-xs'>
      <div className='flex flex-wrap gap-x-3 gap-y-1'>
        <strong>
          {producerId} · 分片 {producer.shard}
        </strong>
        <span>
          {producer.side} · {producer.required ? '必需' : '可选'} · {label(producer.verdict)}
        </span>
        <span>
          清理{' '}
          {producer.cleanup === 'none'
            ? producer.cleanupRequired
              ? '待完成'
              : '无需清理'
            : label(producer.cleanup)}
        </span>
        {event && (
          <span>
            事件 #{event.sequence} · {label(event.phase)} · {event.completed} / {event.planned}
          </span>
        )}
      </div>
      {native && (
        <p className='text-secondary-foreground'>
          {native.workflow} / {native.run} / {native.job} · 第 {native.attempt} 次原生尝试
        </p>
      )}
      {issues
        .filter((issue) => !issue.key)
        .map((issue, index) => (
          <p key={index} className='text-warning-foreground'>
            {issueText(issue)}
          </p>
        ))}
      {source?.runner === 'compile' && !!detail.compiledFiles?.length && (
        <details>
          <summary>实际重编译文件 · {detail.compiledFiles.length}</summary>
          <ul className='mt-2 max-h-64 space-y-1 overflow-y-auto font-mono'>
            {detail.compiledFiles.map((file) => (
              <li key={file}>{file}</li>
            ))}
          </ul>
        </details>
      )}
      {evidence && (
        <details>
          <summary className='text-info-foreground cursor-pointer'>
            选测 · 现行 {evidence.current?.length ?? '未知'} · 候选{' '}
            {evidence.candidate?.length ?? '未知'} · 采用 {evidence.adopted.length} · 实际{' '}
            {evidence.actual?.length ?? '未知'} · 缺项 {evidence.missing?.length ?? '未知'} · 额外{' '}
            {evidence.extra?.length ?? '未知'} · 身份不明 {evidence.ambiguous.length}
          </summary>
          <div className='mt-2 grid gap-1'>
            <p>原生调用 {source?.selection?.invocation ?? '未知'} · 按首次执行计数，重试单列</p>
            {Object.entries({
              发现: evidence.discovered,
              现行选择: evidence.current,
              候选选择: evidence.candidate,
              现行展开: evidence.currentExpected,
              候选展开: evidence.candidateExpected,
              采用计划: evidence.adopted,
              实际执行: evidence.actual,
              候选新增: evidence.added,
              '候选移除（待核实）': evidence.removed,
              保留: evidence.retained,
              现行未知键: evidence.currentUnknown,
              候选未知键: evidence.candidateUnknown,
              实际缺项: evidence.missing,
              额外执行: evidence.extra,
              身份不明: evidence.ambiguous,
              报告未核销: evidence.unaccepted,
            }).map(([name, values]) => (
              <details key={name}>
                <summary className='cursor-pointer'>
                  {name} · {values?.length ?? '未知'}
                </summary>
                {values?.map((value, index) => (
                  <p key={index} className='font-mono break-all'>
                    {value}
                  </p>
                ))}
              </details>
            ))}
          </div>
        </details>
      )}
      {keys.length > 0 && (
        <div className='flex flex-wrap items-center gap-2'>
          <input
            type='search'
            aria-label={producerId + ' 搜索业务 ID 或执行键'}
            placeholder='搜索业务 ID 或执行键'
            value={filter}
            onChange={(event) => setFilter(event.target.value)}
            className='border-border bg-background min-w-0 flex-1 rounded-md border px-3 py-2'
          />
          {keys.length > 1 && (
            <button type='button' aria-pressed={slow} onClick={() => setSlow((value) => !value)}>
              最慢优先
            </button>
          )}
          <span className='tabular-nums'>
            {matches.length} / {keys.length} 个执行键
          </span>
        </div>
      )}
      {matches.map((key) => {
        const unit = actual.get(key)
        const items = planned.get(key) ?? []
        const related = relatedByKey.get(key) ?? []
        const gaps = issuesByKey.get(key) ?? []
        const sample = samplesByKey.get(key)
        const last = unit?.attempts.at(-1)
        const count = items.length
        const state = ambiguous.has(key) ? '身份不明' : last ? label(last.status) : '已计划，未执行'
        return (
          <details key={key} className='bg-background rounded-md px-3 py-2'>
            <summary className='cursor-pointer'>
              <span className='ml-1 font-medium'>{state}</span>
              {unit?.extra && <span> · 计划外</span>}
              {count > 1 && <span> · {count} 项</span>}
              {last && (
                <span>
                  {' '}
                  · {duration(last.durationMs)} ·{' '}
                  {unit?.accepted && !ambiguous.has(key) ? '已核销' : '未核销'}
                </span>
              )}
              <span className='text-secondary-foreground ml-2'>
                {related.map((t) => t.id).join(' · ')}
              </span>
              <p className='text-secondary-foreground mt-1 font-mono'>{key}</p>
            </summary>
            <div className='mt-2 grid gap-1'>
              {gaps.map((issue, index) => (
                <p key={index} className='text-warning-foreground'>
                  {issueText(issue)}
                </p>
              ))}
              {related.map((target, index) => {
                const steps = items.flatMap((item) => item.targets)[index]?.steps
                return (
                  <p key={index}>
                    {target.id} · {target.passed ? '已通过' : '未核销'}
                    {steps?.length ? ' · 必需步骤 ' + steps.join('、') : ''}
                    {target.missingSteps.length ? ' · 缺少 ' + target.missingSteps.join('、') : ''}
                  </p>
                )
              })}
              {unit?.attempts.map((attempt, index) => (
                <p key={index}>
                  重试 {attempt.retry} · {label(attempt.status)} · {duration(attempt.durationMs)} ·
                  采样{attempt.sampleValid ? '有效' : '无效'} {attempt.steps.join('、')}{' '}
                  {attempt.errorRef}
                </p>
              ))}
              {sample && (
                <p>
                  SQL {sample.sqlCount} 次 · 准备 {duration(sample.fixtureMs)} · 预热{' '}
                  {duration(sample.warmupMs)}
                </p>
              )}
            </div>
          </details>
        )
      })}
    </section>
  )
}
