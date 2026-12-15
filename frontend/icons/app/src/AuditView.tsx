import { useState } from 'react'

import type { AuditData } from './spec'

const views = {
  references: '静态引用',
  exact: '精确重复',
  visualCandidates: '相似图形',
  unused: '无静态引用',
  unresolved: '待复核调用',
} as const
const pageSize = 40

export default function AuditView({
  data,
  pending,
  onRefresh,
}: {
  data?: AuditData
  pending: boolean
  onRefresh?: () => void
}) {
  const [view, setView] = useState<keyof typeof views>('references')
  const [query, setQuery] = useState('')
  const [page, setPage] = useState(1)
  const usage = data?.usage.status === 'current' ? data.usage.value : undefined
  const exact = usage?.duplicates.exact ?? []
  const visual = usage?.duplicates.visualCandidates ?? []
  const unused = usage?.assets.filter(({ staticallyReferenced }) => !staticallyReferenced) ?? []
  const rows = {
    references:
      usage?.references.map((ref) => ({
        key: `${ref.file}:${ref.line}:${ref.column}:${ref.use}`,
        detail: [ref.name, ref.use, ref.consumers?.join('、'), ref.styleRisks?.join('、')]
          .filter(Boolean)
          .join(' · '),
      })) ?? [],
    exact: exact.map(({ hash, files }) => ({ key: hash, detail: files.join('\n') })),
    visualCandidates: visual.map(({ hash, files }) => ({ key: hash, detail: files.join('\n') })),
    unused: unused.map(({ file, classification, dynamicConsumersPossible }) => ({
      key: file,
      detail: `${classification}${dynamicConsumersPossible ? ' · 可能被动态引用' : ''}`,
    })),
    unresolved:
      usage?.unresolved.map(({ file, line, reason, detail }) => ({
        key: `${file}:${line ?? 1} · ${reason}`,
        detail,
      })) ?? [],
  }
  const matching = rows[view].filter(({ key, detail }) =>
    `${key} ${detail}`.toLowerCase().includes(query.trim().toLowerCase()),
  )
  const routes = data?.bundle.status === 'current' ? data.bundle.value.routes : undefined
  return (
    <section className='audit-content'>
      <div className='audit-heading'>
        <h2>引用与资源</h2>
        {onRefresh && (
          <button type='button' className='subtle' onClick={onRefresh} disabled={pending}>
            刷新报告
          </button>
        )}
      </div>
      {usage ? (
        <>
          <p className='muted'>
            快照 <code>{usage.snapshotId.slice(0, 12)}</code> ·{' '}
            {new Date(usage.generatedAt).toLocaleString('zh-CN')}
          </p>
          <div className='filter-bar'>
            <label className='search-field'>
              <span>过滤审计结果</span>
              <input
                type='search'
                value={query}
                onChange={(event) => {
                  setQuery(event.target.value)
                  setPage(1)
                }}
              />
            </label>
            <label className='select-field'>
              <span>范围</span>
              <select
                value={view}
                onChange={(event) => {
                  setView(event.target.value as keyof typeof views)
                  setPage(1)
                }}
              >
                {Object.entries(views).map(([key, label]) => (
                  <option value={key} key={key}>
                    {label} ({rows[key as keyof typeof views].length})
                  </option>
                ))}
              </select>
            </label>
          </div>
          <div className='table-box'>
            <table>
              <thead>
                <tr>
                  <th scope='col'>位置或哈希</th>
                  <th scope='col'>记录</th>
                </tr>
              </thead>
              <tbody>
                {matching.slice(0, page * pageSize).map(({ key, detail }) => (
                  <tr key={`${key}:${detail}`}>
                    <td>
                      <code>{key}</code>
                    </td>
                    <td className='audit-cell'>{detail}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {!matching.length && <p className='empty-state'>当前筛选条件下没有记录。</p>}
          {matching.length > page * pageSize && (
            <button className='more-button' type='button' onClick={() => setPage(page + 1)}>
              加载更多
            </button>
          )}
        </>
      ) : (
        <p className='empty-state' role='status'>
          {data?.usage.status === 'stale'
            ? '引用报告已过期，请重新运行引用扫描。'
            : pending
              ? '正在校验报告…'
              : '当前环境没有可用的内部引用报告。'}
        </p>
      )}
      <div className='audit-heading'>
        <h2>宿主实测</h2>
      </div>
      {routes?.length ? (
        <div className='table-box'>
          <table>
            <thead>
              <tr>
                <th scope='col'>宿主</th>
                <th scope='col'>路由</th>
                <th scope='col'>原始 JS (B)</th>
                <th scope='col'>gzip (B)</th>
                <th scope='col'>Brotli (B)</th>
                <th scope='col'>系统图标独立请求</th>
                <th scope='col'>依据</th>
              </tr>
            </thead>
            <tbody>
              {routes.map((route) => {
                const browser =
                  route.browser?.status === 'measured' && route.buildVerified
                    ? route.browser.first?.resources.js?.bytes
                    : undefined
                const js = browser ?? route.staticGraph?.js
                return (
                  <tr key={route.id}>
                    <td>{route.host}</td>
                    <td>{route.path}</td>
                    <td>{js?.bytes ?? '未测'}</td>
                    <td>{js?.gzipBytes ?? '未测'}</td>
                    <td>{js?.brotliBytes ?? '未测'}</td>
                    <td>
                      {route.attribution?.status === 'measured'
                        ? route.attribution.independentRequests
                        : '未核实'}
                    </td>
                    <td>{browser ? '浏览器首屏' : js ? '静态模块图' : '未测'}</td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        </div>
      ) : (
        <p className='empty-state'>
          {data?.bundle.status === 'stale'
            ? '当前工作区与测量快照不同，待复测。'
            : '当前环境没有已验证的测量报告。'}
        </p>
      )}
    </section>
  )
}
