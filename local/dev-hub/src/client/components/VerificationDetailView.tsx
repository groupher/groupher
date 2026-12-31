import { assertionValues, type VerificationDetail } from '@shared/verification'

import { duration, issueText } from './verification-detail'
import { VerificationRunner } from './VerificationRunner'
import { VerificationTiming } from './VerificationTiming'

const codeRunners = new Set(['compile', 'exunit', 'vitest'])
const groups = ['代码验证', '业务验收']

/** 按当前尝试展示可信判定、活动进度和执行证据。 */
export function VerificationDetailView({ detail }: { detail: VerificationDetail }) {
  const { row, plan, snapshot } = detail
  const { bind, activity, failures, reasons, notApplicable } = snapshot
  const required = new Set(
    snapshot.runners.flatMap((r) => r.producers.filter((p) => p.required).map((p) => p.producerId)),
  )
  const confirmed = failures.filter((issue) => !issue.producerId || required.has(issue.producerId))
  const first = activity.firstFailure
  const assertion = assertionValues(first?.errorRef)
  const latest = Math.max(0, ...activity.progress.map((event) => event.at))
  const wall = row.wallMs ?? (row.state === 'running' ? snapshot.generatedAt - row.startedAt : null)
  const runners = new Set([
    ...snapshot.runners.map((r) => r.runner),
    ...notApplicable.map((r) => r.runner),
  ])
  const graph = plan.policy.graph
  const priority = graph?.files.filter((f) => f.reasons.length)
  const evidence = { 工具: plan.tools, 环境: plan.environment, 采样: plan.sampling }
  return (
    <article className='text-foreground grid min-w-0 gap-5 text-sm wrap-anywhere'>
      {graph && priority && (
        <section className='grid gap-2'>
          <strong>TestGraph · 全量反馈 · 不签收</strong>
          <p>
            运行 {bind.verificationId} · 尝试 {bind.attempt}
          </p>
          <p>
            计划 {snapshot.counts.planned} 项 · 已报告{' '}
            {activity.progress[0]?.completed ?? snapshot.counts.completed} 项 · {row.freshness}
          </p>
          <p>
            建档 {graph.cache} · 调度 {graph.mode} · 优先提示 {priority.length} 个文件
          </p>
          <p>
            证据缺口 {graph.unknown.join('、') || '无'} · 未签收记录 {snapshot.missing.length} 条
          </p>
          {priority.length > 0 && (
            <details>
              <summary>优先原因</summary>
              {priority.map((file) => (
                <p key={file.pathDigest}>
                  {file.pathDigest.slice(0, 12)} · {file.reasons.join('、')} · {file.keys.length} 项
                </p>
              ))}
            </details>
          )}
        </section>
      )}
      {(first || confirmed.length > 0) && (
        <section
          role='alert'
          className='border-destructive/30 bg-destructive/5 text-destructive-foreground rounded-xl border p-4'
        >
          {first && (
            <div>
              <strong>首个可信失败事件</strong>
              {assertion && (
                <p>
                  预期 {String(assertion.expected)} · 实际 {String(assertion.actual)}
                </p>
              )}
              <p className='mt-1 font-mono text-xs'>
                {first.producerId} · {new Date(first.at).toLocaleTimeString()} · {first.errorRef}
              </p>
            </div>
          )}
          {confirmed.length > 0 && (
            <strong>{confirmed.length === 1 ? '判定失败' : '判定失败 · 先后顺序未知'}</strong>
          )}
          {confirmed.map((issue, index) => (
            <p className='mt-1 font-mono text-xs' key={index}>
              {issueText(issue)}
            </p>
          ))}
        </section>
      )}
      <header className='space-y-2'>
        <div className='flex flex-wrap items-baseline gap-x-3 gap-y-1 tabular-nums'>
          <strong>已用 {duration(wall)}</strong>
          <span>{plan.changes} 个变更</span>
          <span>最近事件 {latest ? new Date(latest).toLocaleTimeString() : '未知'}</span>
          <span>{snapshot.comparable ? '可比' : '不可比'}</span>
        </div>
        <details className='text-xs'>
          <summary className='text-info-foreground cursor-pointer'>版本与运行环境</summary>
          <dl className='mt-2 grid gap-1 font-mono'>
            {Object.entries({
              工作区: bind.workspaceId,
              基准: bind.baseCommit,
              候选: bind.candidateCommit,
              工作区摘要: bind.workspaceDigest,
              计划摘要: bind.planDigest,
              模式: plan.mode,
              策略: graph ? 'TestGraph' : (plan.policy.profile ?? '未知'),
            }).map(([name, value]) => (
              <div key={name} className='flex flex-wrap gap-x-2'>
                <dt className='text-secondary-foreground'>{name}</dt>
                <dd>{String(value)}</dd>
              </div>
            ))}
            {Object.entries(evidence).map(([name, values]) => (
              <div key={name} className='flex flex-wrap gap-x-2'>
                <dt className='text-secondary-foreground'>{name}</dt>
                <dd>
                  {Object.entries(values)
                    .map(([key, value]) => key + ' ' + value)
                    .join(' · ') || '未知'}
                </dd>
              </div>
            ))}
          </dl>
        </details>
      </header>
      {(snapshot.cleanupPending ||
        snapshot.drift ||
        snapshot.monitoringGap ||
        activity.gaps.length > 0 ||
        activity.conflicts.length > 0 ||
        activity.timedOut.length > 0) && (
        <div className='bg-warning/10 text-warning-foreground space-y-1 rounded-lg p-3'>
          {snapshot.cleanupPending && <p>必要清理未完成</p>}
          {snapshot.drift && <p>运行期间工作区发生变化</p>}
          {snapshot.monitoringGap && <p>工作区监测存在缺口</p>}
          {activity.gaps.map(({ producerId }, index) => (
            <p key={index}>{producerId} · 事件缺口</p>
          ))}
          {activity.conflicts.map(({ producerId, reason }, index) => (
            <p key={index}>
              {producerId} · 事件冲突 · {reason}
            </p>
          ))}
          {activity.timedOut.map((id) => (
            <p key={id}>{id} · 心跳超时</p>
          ))}
        </div>
      )}
      {groups.map((name, index) => (
        <section key={name} className='grid min-w-0 content-start gap-2'>
          <h3 className='font-semibold'>{name}</h3>
          {[...runners]
            .filter((runner) => codeRunners.has(runner) === (index === 0))
            .map((runner) => (
              <VerificationRunner key={runner} runner={runner} detail={detail} />
            ))}
          {![...runners].some((runner) => codeRunners.has(runner) === (index === 0)) && (
            <p className='text-secondary-foreground'>未知 · 无计划记录</p>
          )}
        </section>
      ))}
      {reasons.some((issue) => !issue.producerId && issue.status !== 'failed') && (
        <div className='text-warning-foreground'>
          {reasons
            .filter((issue) => !issue.producerId && issue.status !== 'failed')
            .map((issue, i) => (
              <p key={i}>{issueText(issue)}</p>
            ))}
        </div>
      )}
      {['e2e', 'ssr', 'bundle', 'load'].some((name) => !runners.has(name)) && (
        <p className='text-secondary-foreground text-xs'>
          本轮未接入{' '}
          {['e2e', 'ssr', 'bundle', 'load']
            .filter((name) => !runners.has(name))
            .map((n) => n.toUpperCase())
            .join(' · ')}
        </p>
      )}
      <VerificationTiming timeline={snapshot.timeline} />
      <p className='text-secondary-foreground text-xs'>
        自动化覆盖率、业务覆盖率、当前版本验证率未知 · 缺少适用验收项及业务总数
      </p>
    </article>
  )
}
