import { useEffect, useRef, useState } from 'react'
import type { ScenarioRunControl } from '../../server/scenario-run-control.ts'
import { requestScenarioControl } from '../lib/hub-client'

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
    let timer: ReturnType<typeof setTimeout> | undefined
    async function refresh() {
      try {
        const current = await requestScenarioControl<Receipt>(encodeURIComponent(run), 'GET', {
          signal: controller.signal,
        })
        if (controller.signal.aborted) return
        setReceipt((previous) =>
          previous?.id === current.id &&
          previous.phase === 'cancelling' &&
          current.phase === 'running'
            ? previous
            : current,
        )
        if (active(current)) timer = setTimeout(refresh, 1500)
        else sessionStorage.removeItem(currentRun)
      } catch {
        if (controller.signal.aborted) return
        setError('无法读取当前运行状态。请核对 Hub 实例和场景报告。')
        sessionStorage.removeItem(currentRun)
        setRun('')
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
            disabled={pending || active(receipt) || (!!run && !receipt)}
          />
        </label>
        <button disabled={pending || active(receipt) || (!!run && !receipt)}>预览</button>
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
                const started = await requestScenarioControl<Receipt>(
                  encodeURIComponent(id) + '/start',
                  'POST',
                )
                sessionStorage.setItem(currentRun, started.id)
                setReceipt(started)
                setRun(started.id)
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
                  setReceipt(
                    await requestScenarioControl<Receipt>(
                      encodeURIComponent(receipt.id) + '/cancel',
                      'POST',
                    ),
                  )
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
      {error && <p role='alert'>{error}</p>}
    </details>
  )
}
