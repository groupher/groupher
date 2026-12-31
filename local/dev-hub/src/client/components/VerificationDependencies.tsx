import { useEffect, useState } from 'react'

import type { DependencyEdge, DependencyHistory } from '../../shared/verification-dependencies'

const labels = { compile: '编译', export: '导出', runtime: '运行时', recompiled: '传递重编译' }

function edges(rows: DependencyEdge[]) {
  return (
    <ul>
      {rows.map(({ from, to, type, file }, index) => (
        <li key={index}>
          {from} → {to} · {type} · {file}
        </li>
      ))}
    </ul>
  )
}

function paths(label: string, files: string[] | null | undefined) {
  if (!files) return <p>{label}未知</p>
  return (
    <details>
      <summary>
        {label} {files.length}
      </summary>
      <ul>
        {files.map((file) => (
          <li key={file}>{file}</li>
        ))}
      </ul>
    </details>
  )
}

/** 浏览本工作树的依赖归档，按模块查看消费关系和可比较的历史变化。 */
export function VerificationDependencies() {
  const [data, setData] = useState<DependencyHistory>()
  const [error, setError] = useState(false)
  const [id, select] = useState('')
  const [baseline, compare] = useState('')
  const [module, filter] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    const query = new URLSearchParams({ id, baseline, module })
    setError(false)
    setData(undefined)
    fetch('/api/verification-dependencies?' + query, { signal: controller.signal })
      .then((response) => {
        if (!response.ok) throw new Error()
        return response.json()
      })
      .then((history) => {
        if (!controller.signal.aborted) setData(history)
      })
      .catch(() => {
        if (!controller.signal.aborted) setError(true)
      })
    return () => controller.abort()
  }, [id, baseline, module])
  const archive = data?.archives.find((row) => !id || row.id === id)
  const detail = data?.detail
  const diff = detail?.comparison
  const options = data?.archives.map((row) => (
    <option key={row.id} value={row.id}>
      {row.captured ?? '时间未知'} · {row.revision?.slice(0, 10) ?? '版本未知'} ·{' '}
      {row.dirty ? '有改动' : row.dirty === false ? '干净' : '状态未知'} · {row.target ?? '全局'} ·{' '}
      {row.id.slice(0, 6)}
    </option>
  ))
  return (
    <section className='scenario-history verification-dependencies space-y-3'>
      <h2 className='text-lg font-semibold'>依赖报告</h2>
      {error && <p role='alert'>无法读取依赖报告</p>}
      {!data && !error && <p>读取中…</p>}
      {data?.unavailable ? <p role='alert'>{data.unavailable} 份归档不可用或超出读取上限</p> : null}
      {data && !archive && <p>当前工作树暂无选定报告</p>}
      {archive && (
        <>
          <label>
            历史报告{' '}
            <select
              value={archive.id}
              onChange={(event) => {
                select(event.target.value)
                compare('')
                filter('')
              }}
            >
              {options}
            </select>
          </label>
          <p>
            编译清单{archive.compile ? '已核验' : '未知'} · 测试清单
            {archive.tests ? '已核验' : '未知'}
          </p>
          {!detail && <p>传播估算未知</p>}
        </>
      )}
      {detail && (
        <>
          {detail.hidden > 0 && (
            <p role='alert'>已隐藏 {detail.hidden} 条无法安全展示的模块或依赖边</p>
          )}
          <label>
            模块{' '}
            <select value={module} onChange={(event) => filter(event.target.value)}>
              <option value=''>全部模块</option>
              {detail.modules.map((name) => (
                <option key={name}>{name}</option>
              ))}
            </select>
          </label>
          <details>
            <summary>按文件数排名</summary>
            {Object.entries(detail.rankings).map(([edgeType, rows]) => (
              <div key={edgeType}>
                <h4>{labels[edgeType as keyof typeof labels]}</h4>
                <ol>
                  {rows.map((row) => (
                    <li key={row.module}>
                      {row.module} · {row.count}
                    </li>
                  ))}
                </ol>
              </div>
            ))}
          </details>
          <details>
            <summary>依赖边 {detail.edges.length} · 被引用模块 → 消费方</summary>
            {edges(detail.edges)}
          </details>
          {detail.impact && (
            <>
              {paths('估算重编译文件', detail.impact.files)}
              {paths('估算受影响测试', detail.impact.tests)}
              {paths('实测编译文件', detail.actual)}
            </>
          )}
          <label>
            对照基准{' '}
            <select value={baseline} onChange={(event) => compare(event.target.value)}>
              <option value=''>请选择</option>
              {options}
            </select>
          </label>
          {diff === null && <p>无法比较，请核对目标、工具链、清单与采集范围</p>}
          {diff && (
            <>
              <details>
                <summary>新增依赖边 {diff.edges.added.length}</summary>
                {edges(diff.edges.added)}
              </details>
              <details>
                <summary>消失依赖边 {diff.edges.removed.length}</summary>
                {edges(diff.edges.removed)}
              </details>
              {diff.files && (
                <>
                  {paths('新增估算文件', diff.files.added)}
                  {paths('移除估算文件', diff.files.removed)}
                  {paths('新增受影响测试', diff.tests?.added)}
                  {paths('移除受影响测试', diff.tests?.removed)}
                </>
              )}
            </>
          )}
        </>
      )}
    </section>
  )
}
