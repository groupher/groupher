import type { VerificationDetail, VerificationIndex, VerificationRow } from '@shared/verification'
import { RefreshCw } from 'lucide-react'
import { useEffect, useState } from 'react'

import { attemptKey, selectAttempt, useVerification } from './useVerification'
import { duration } from './verification-detail'
import { VerificationComparison } from './VerificationComparison'
import { VerificationDependencies } from './VerificationDependencies'
import { VerificationDetailView } from './VerificationDetailView'

const endpoint = '/api/verifications'
const labels: Record<string, string> = {
  planned: '已计划',
  running: '运行中',
  finished: '已结束',
  cancelled: '已取消',
  unknown: '未知',
  current: '当前版本',
  stale: '已过期',
  targeted: '指定目标',
  affected: '受影响范围',
  passed: '通过',
  failed: '失败',
  incomplete: '未完成',
  blocked: '阻塞',
  local: '本地',
  import: '导入',
}
const label = (value: string) => labels[value] ?? value
const time = (ms: number) => new Date(ms).toLocaleString()

/** 按工作区浏览验证尝试，固定选择并独立读取依赖报告。 */
export function VerificationPanel() {
  const [dependencies, showDependencies] = useState(false)
  const [refresh, setRefresh] = useState(0)
  const index = useVerification<VerificationIndex>(endpoint, refresh)
  const workspace = index?.data?.workspaceId
  const storageKey = 'dev-hub:verification:' + workspace
  const [selection, setSelection] = useState<{ workspace?: string; key: string }>()
  const pinned = selection?.workspace === workspace ? (selection?.key ?? '') : ''
  const attempts = index?.data && selectAttempt(index.data, pinned)
  const selected = attempts?.selected
  const key = selected && attemptKey(selected)
  const result = useVerification<VerificationDetail>(
    key && pinned === key && !dependencies ? endpoint + '/' + key : '',
    refresh,
  )
  const detail = result?.data

  useEffect(() => {
    if (!workspace || selection?.workspace === workspace) return
    setSelection({ workspace, key: sessionStorage.getItem(storageKey) ?? '' })
  }, [workspace, storageKey, selection])

  useEffect(() => {
    if (workspace && selection?.workspace === workspace && !pinned && key) {
      sessionStorage.setItem(storageKey, key)
      setSelection({ workspace, key })
    }
  }, [workspace, storageKey, selection, pinned, key])

  function choose(row?: VerificationRow) {
    const next = row ? attemptKey(row) : ''
    if (next) sessionStorage.setItem(storageKey, next)
    else sessionStorage.removeItem(storageKey)
    setSelection({ workspace, key: next })
  }

  return (
    <section className='verification-panel space-y-4 text-sm'>
      <div className='border-border flex flex-wrap items-center gap-3 border-b pb-3'>
        <button aria-pressed={!dependencies} onClick={() => showDependencies(false)}>
          验证记录
        </button>
        <button aria-pressed={dependencies} onClick={() => showDependencies(true)}>
          依赖分析
        </button>
        {!dependencies && (
          <button
            className='border-border bg-card hover:bg-secondary ml-auto flex items-center gap-2 rounded-lg border px-3 py-2'
            onClick={() => setRefresh((value) => value + 1)}
          >
            <RefreshCw size={15} aria-hidden />
            刷新
          </button>
        )}
      </div>
      {dependencies ? (
        <VerificationDependencies />
      ) : (
        <>
          {workspace && (
            <p className='text-secondary-foreground'>
              工作区 <code>{workspace}</code>{' '}
              {index?.readAt && <>· 列表读取于 {time(index.readAt)}</>}
            </p>
          )}
          {index?.failed && (
            <p role='alert' className='text-destructive-foreground'>
              列表读取失败，正在重试{index.data && '，显示上次读取的记录'}
            </p>
          )}
          {!index && <p role='status'>读取验证记录中…</p>}
          {!!index?.data?.unavailable && (
            <p role='alert' className='text-warning-foreground'>
              {index.data.unavailable} 份记录无法读取或核验
            </p>
          )}
          {attempts && (
            <div className='grid gap-5 lg:grid-cols-4'>
              <aside className='min-w-0 space-y-4 lg:col-span-1'>
                {(
                  [
                    ['活动运行', attempts.active],
                    ['历史记录', attempts.historical],
                  ] as const
                ).map(([title, rows]) => (
                  <section key={title}>
                    <h2 className='mb-2 font-semibold'>
                      {title} · {rows.length}
                    </h2>
                    <div className='max-h-96 space-y-2 overflow-y-auto p-1'>
                      {rows.map((row) => (
                        <button
                          key={attemptKey(row)}
                          aria-current={key === attemptKey(row) ? 'true' : undefined}
                          onClick={() => choose(row)}
                          className='border-border bg-card hover:bg-secondary aria-[current=true]:border-primary aria-[current=true]:bg-info/5 block w-full rounded-xl border p-3 text-left'
                        >
                          <span className='flex flex-wrap justify-between gap-1 font-medium'>
                            <span>
                              {label(row.state)} · {label(row.verdict)}
                            </span>
                            <span
                              className={
                                row.freshness === 'current'
                                  ? 'text-success-foreground'
                                  : 'text-warning-foreground'
                              }
                            >
                              {label(row.freshness)}
                            </span>
                          </span>
                          <span className='text-secondary-foreground mt-1 block'>
                            {row.label && <>{row.label} · </>}
                            {row.initiator} · {label(row.source)} · 第 {row.attempt} 次
                          </span>
                          <span className='text-secondary-foreground block'>
                            {time(row.startedAt)}
                          </span>
                          <span className='mt-1 block'>
                            {label(row.scope)} ·{' '}
                            <code title={row.candidateCommit}>
                              {row.candidateCommit.slice(0, 9)}
                            </code>{' '}
                            · <code title={row.id}>{row.id.slice(0, 8)}</code>
                          </span>
                          {row.wallMs !== null && (
                            <span className='text-secondary-foreground mt-1 block text-xs tabular-nums'>
                              首次反馈 {duration(row.firstFeedbackMs)} · 总计 {duration(row.wallMs)}
                            </span>
                          )}
                        </button>
                      ))}
                    </div>
                  </section>
                ))}
              </aside>
              <div className='min-w-0 space-y-3 lg:col-span-3'>
                {!selected && pinned && (
                  <p role='alert'>
                    固定的尝试暂不可用。
                    <button className='text-info-foreground underline' onClick={() => choose()}>
                      选择最新记录
                    </button>
                  </p>
                )}
                {!selected && !pinned && <p>当前工作区暂无验证记录，可查看依赖分析。</p>}
                {selected && (
                  <>
                    <header className='border-border bg-card space-y-2 rounded-xl border p-4'>
                      <h2 className='text-base font-semibold'>
                        {attempts.active.includes(selected) ? '活动运行' : '历史记录'} ·{' '}
                        {selected.label && <>{selected.label} · </>}
                        {label(selected.scope)} · {selected.initiator} · {label(selected.source)} ·
                        第 {selected.attempt} 次
                      </h2>
                      <p className='text-secondary-foreground'>
                        运行 <code title={selected.id}>{selected.id.slice(0, 12)}</code> · 候选{' '}
                        <code title={selected.candidateCommit}>
                          {selected.candidateCommit.slice(0, 12)}
                        </code>
                      </p>
                      {detail && (
                        <p>
                          {label(detail.row.state)} · {label(detail.row.verdict)} ·{' '}
                          {label(detail.row.freshness)} ·{' '}
                          {result.failed || index?.failed
                            ? '上次快照，等待重连'
                            : detail.row.verified
                              ? '已验证'
                              : '未验证'}
                        </p>
                      )}
                      {detail && (
                        <p className='text-secondary-foreground text-xs'>
                          快照 v{detail.snapshot.version} · 生成于{' '}
                          {time(detail.snapshot.generatedAt)} · 读取于{' '}
                          {time(result.readAt ?? detail.snapshot.generatedAt)}
                        </p>
                      )}
                    </header>
                    {result?.failed && (
                      <p role='alert' className='text-destructive-foreground'>
                        详情读取失败，正在重试{detail && '，显示上次读取的快照'}
                      </p>
                    )}
                    {!result && <p role='status'>读取验证详情中…</p>}
                    {detail && <VerificationDetailView key={key} detail={detail} />}
                    {detail && detail.row.state === 'finished' && (
                      <VerificationComparison
                        key={'compare-' + key}
                        detail={detail}
                        history={attempts.historical}
                      />
                    )}
                  </>
                )}
              </div>
            </div>
          )}
        </>
      )}
    </section>
  )
}
