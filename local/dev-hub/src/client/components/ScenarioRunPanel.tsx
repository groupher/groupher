import { useEffect, useRef, useState } from 'react'
import type { ScenarioRunControl } from '../../server/scenario-run-control.ts'
import { requestScenarioControl, ScenarioControlHTTPError } from '../lib/hub-client'

type Preview = Awaited<ReturnType<ScenarioRunControl['preview']>>
type Receipt = ReturnType<ScenarioRunControl['status']>
const currentRun = 'groupher-scenario-run'
const phases = {
  running: '运行中',
  cancelling: '取消中',
  completed: '通过',
  cancelled: '已取消',
  failed: '未通过',
}
const active = (receipt?: Receipt) =>
  receipt?.phase === 'running' || receipt?.phase === 'cancelling'

export function ScenarioRunPanel() {
  const [ids, setIds] = useState('post.publish')
  const [preview, setPreview] = useState<Preview>()
  const [run, setRun] = useState(() => sessionStorage.getItem(currentRun) ?? '')
  const [receipt, setReceipt] = useState<Receipt>()
  const [pending, setPending] = useState(false)
  const [error, setError] = useState('')
  const [statusError, setStatusError] = useState('')
  const busy = useRef(false)

  async function perform(action: () => Promise<void>) {
    if (busy.current) return
    busy.current = true
    setPending(true)
    setError('')
    try {
      await action()
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : '场景操作失败')
    } finally {
      busy.current = false
      setPending(false)
    }
  }

  useEffect(() => {
    if (!run) return
    const controller = new AbortController()
    const discoveryDeadline = Date.now() + 10_000
    let timer: ReturnType<typeof setTimeout> | undefined
    let missing = 0
    async function refresh() {
      try {
        const current = await requestScenarioControl<Receipt>(encodeURIComponent(run), 'GET', {
          signal: AbortSignal.any([controller.signal, AbortSignal.timeout(5000)]),
        })
        if (controller.signal.aborted) return
        missing = 0
        setStatusError('')
        setReceipt((previous) =>
          previous?.id === current.id &&
          previous.phase === 'cancelling' &&
          current.phase === 'running'
            ? previous
            : current,
        )
        if (active(current)) timer = setTimeout(refresh, 1500)
        else {
          sessionStorage.removeItem(currentRun)
          setRun('')
        }
      } catch (error) {
        if (controller.signal.aborted) return
        missing =
          error instanceof ScenarioControlHTTPError &&
          error.status === 404 &&
          error.code === 'scenario_run_missing'
            ? missing + 1
            : 0
        if (missing >= 3 && Date.now() >= discoveryDeadline) {
          sessionStorage.removeItem(currentRun)
          setReceipt(undefined)
          setRun('')
          setStatusError('当前 Hub 没有该运行。请先查看历史报告，再重新预览。')
          return
        }
        setStatusError('暂未取得运行状态，正在重试。')
        timer = setTimeout(refresh, 1500)
      }
    }
    void refresh()
    return () => {
      controller.abort()
      clearTimeout(timer)
    }
  }, [run])

  return (
    <details>
      <summary>运行本机 System 场景</summary>
      <form
        onSubmit={(event) => {
          event.preventDefault()
          setPreview(undefined)
          void perform(async () => {
            setPreview(
              await requestScenarioControl<Preview>('preview', 'POST', {
                ids: ids.split(/[\s,，]+/u).filter(Boolean),
              }),
            )
          })
        }}
      >
        <label>
          业务 ID{' '}
          <input
            value={ids}
            onChange={(event) => {
              setIds(event.target.value)
              setPreview(undefined)
            }}
            disabled={pending || !!run}
          />
        </label>
        <button disabled={pending || !!run}>预览</button>
      </form>
      {preview && (
        <section aria-label='运行预览'>
          <p>候选 {preview.candidate}</p>
          <p>计划 {preview.plan}</p>
          <ul>
            {preview.keys.map((key) => (
              <li key={key}>{key}</li>
            ))}
          </ul>
          <button
            disabled={pending}
            onClick={() =>
              void perform(async () => {
                const id = preview.id
                setPreview(undefined)
                setReceipt(undefined)
                sessionStorage.setItem(currentRun, id)
                setRun(id)
                setStatusError('正在确认启动状态。')
                await requestScenarioControl<Receipt>(encodeURIComponent(id) + '/start', 'POST', {
                  signal: AbortSignal.timeout(5000),
                }).catch((error) => {
                  if (error instanceof ScenarioControlHTTPError && error.status < 500) throw error
                })
              })
            }
          >
            确认启动
          </button>
        </section>
      )}
      {receipt && (
        <section aria-live='polite'>
          <p>
            {phases[receipt.phase]} · {receipt.plan}
          </p>
          <p>
            分片结算 {receipt.completed} / {receipt.total}
          </p>
          {receipt.phase === 'running' && (
            <button
              disabled={pending}
              onClick={() =>
                void perform(async () => {
                  const cancelled = await requestScenarioControl<Receipt>(
                    encodeURIComponent(receipt.id) + '/cancel',
                    'POST',
                    { signal: AbortSignal.timeout(5000) },
                  )
                  setReceipt((previous) => (active(previous) ? cancelled : previous))
                })
              }
            >
              取消
            </button>
          )}
          {!active(receipt) && (
            <p>
              {receipt.cleanup === 'cleaned'
                ? '清理已确认。刷新可查看本次报告。'
                : '清理未确认。请保留原报告，按场景指南回收本轮 Seed 后再运行。'}
            </p>
          )}
        </section>
      )}
      {statusError && <p role='status'>{statusError}</p>}
      {error && <p role='alert'>{error}</p>}
    </details>
  )
}
