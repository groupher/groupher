import { useEffect, useState } from 'react'
import type { scenarioReports } from '../../server/scenario-reports.ts'
import { ScenarioRunPanel } from './ScenarioRunPanel'

type History = Awaited<ReturnType<typeof scenarioReports>>
const tabs = ['Overview', 'Cases', 'Runs'] as const

export function ScenarioHistory() {
  const [data, setData] = useState<History>()
  const [error, setError] = useState(false)
  const [tab, setTab] = useState<(typeof tabs)[number]>('Overview')
  const [selected, select] = useState(0)
  const [filter, setFilter] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    fetch('/api/scenarios', { signal: controller.signal })
      .then((response) => {
        if (!response.ok) throw new Error()
        return response.json()
      })
      .then(setData)
      .catch(() => {
        if (!controller.signal.aborted) setError(true)
      })
    return () => controller.abort()
  }, [])
  const run = data?.runs[selected]
  return (
    <main className='app-shell scenario-history'>
      <a href='./'>← Dev Hub</a>
      <h1>Scenarios</h1>
      <ScenarioRunPanel />
      {error && <p role='alert'>无法读取本地报告</p>}
      {!data && !error && <p>读取中…</p>}
      {data?.unavailable ? <p role='alert'>{data.unavailable} 份报告不完整或无法核验</p> : null}
      {data && !run && <p>当前工作树暂无 System 报告</p>}
      {run && data && (
        <>
          <label>
            运行{' '}
            <select value={selected} onChange={(event) => select(Number(event.target.value))}>
              {data.runs.map((item, index) => (
                <option key={item.directory} value={index}>
                  {item.commit.slice(0, 9)} · {item.passed ? '通过' : '未通过'} ·{' '}
                  {new Date(item.updated).toLocaleString()}
                </option>
              ))}
            </select>
          </label>
          <nav>
            {tabs.map((name) => (
              <button key={name} aria-pressed={tab === name} onClick={() => setTab(name)}>
                {name}
              </button>
            ))}
          </nav>
          {tab === 'Overview' && (
            <>
              <h2>
                {run.passed ? '通过' : '未通过'} · {run.shards.length} 个执行键
              </h2>
              <p>
                {run.shards.filter((item) => item.status === 'blocked').length} 阻塞 ·{' '}
                {run.shards.filter((item) => item.status === 'failed').length} 失败 ·{' '}
                {run.cases.filter((item) => item.status === 'missing').length} 缺口
              </p>
              <p>
                业务记录 {new Set(run.cases.map((item) => item.id)).size} · 验收项{' '}
                {run.cases.length}
              </p>
              <p>候选 {run.commit}</p>
              <p>计划 {run.plan}</p>
              <details>
                <summary>预览执行范围</summary>
                {run.shards.map((item) => (
                  <section key={item.key}>
                    <h3>{item.key}</h3>
                    <p>{item.source}</p>
                    <p>
                      {[
                        ...new Set(
                          run.cases
                            .filter((entry) => entry.key === item.key)
                            .map((entry) => entry.id),
                        ),
                      ].join('、')}
                    </p>
                    <ol>
                      {item.steps.map((step) => (
                        <li key={step.name}>
                          {step.name} · {step.status}
                        </li>
                      ))}
                    </ol>
                  </section>
                ))}
              </details>
            </>
          )}
          {tab === 'Cases' && (
            <>
              <label>
                业务 ID <input value={filter} onChange={(event) => setFilter(event.target.value)} />
              </label>
              {run.cases
                .filter((item) => item.id.includes(filter))
                .map((item, index) => (
                  <details key={index}>
                    <summary>
                      {item.id} · {item.status} · {item.key}
                    </summary>
                    {item.steps.map((step) => (
                      <p key={step.step}>
                        {step.step} · {step.status}
                      </p>
                    ))}
                  </details>
                ))}
            </>
          )}
          {tab === 'Runs' &&
            run.shards.map((item) => (
              <details key={item.key}>
                <summary>
                  {item.key} · {item.status} · {item.durationMs} ms
                </summary>
                <p>
                  运行 {item.run} · 第 {item.attempt} 次 · {item.environment ?? '离线'}
                </p>
                {item.stage && <p>阶段 {item.stage}</p>}
                <p>{item.source}</p>
                {item.steps
                  .filter((step) => step.status !== 'passed')
                  .map((step) => (
                    <p key={step.name}>
                      {step.name} · {step.status}
                    </p>
                  ))}
              </details>
            ))}
        </>
      )}
    </main>
  )
}
