import { lazy, Suspense, useEffect, useState } from 'react'

import { selectedProvider, sizes } from './catalog'
import CatalogView from './CatalogView'
import type { AuditData, Collection, IconSize } from './spec'

const AuditView = import.meta.env.DEV ? lazy(() => import('./AuditView')) : null
const CompareView = lazy(() => import('./CompareView'))
const HubView = lazy(() => import('./HubView'))

const nav: Record<Collection, { label: string; description: string }> = {
  site: { label: 'Site Icons', description: '按操作语义查找随应用构建的系统图标。' },
  logos: { label: 'Logos', description: '查找平台、社交和产品标识及其许可。' },
  hub: { label: 'IconHub', description: '浏览用户可保存的图标库和技术品牌。' },
  compare: { label: 'Compare', description: '查看同一语义在各 Provider 的形状、状态和覆盖。' },
  audit: { label: 'Audit', description: '查找引用、重复候选、待复核动态调用和宿主实测。' },
}

function activeCollection(): Collection {
  const value = window.location.hash.slice(1)
  return Object.hasOwn(nav, value) && (value !== 'audit' || import.meta.env.DEV)
    ? (value as Collection)
    : 'site'
}

export default function App() {
  const [collection, setCollection] = useState(activeCollection)
  const [size, setSize] = useState<IconSize>('lg')
  const [theme, setTheme] = useState<'light' | 'dark'>(() =>
    window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light',
  )
  const [compared, setCompared] = useState<string>()
  const [audit, setAudit] = useState<AuditData>()
  const [pending, setPending] = useState(() => import.meta.env.DEV && collection === 'audit')
  const [refresh, setRefresh] = useState(0)

  useEffect(() => {
    const navigate = () => setCollection(activeCollection())
    window.addEventListener('hashchange', navigate)
    return () => window.removeEventListener('hashchange', navigate)
  }, [])
  useEffect(() => {
    document.documentElement.dataset.theme = theme
  }, [theme])
  useEffect(() => {
    if (!import.meta.env.DEV || collection !== 'audit') return
    const request = new AbortController()
    async function load() {
      setPending(true)
      try {
        const response = await fetch('/gallery-audit', { signal: request.signal })
        if (!response.ok) throw new Error('Audit unavailable')
        const data: AuditData = await response.json()
        if (!request.signal.aborted) setAudit(data)
      } catch {
        if (!request.signal.aborted) setAudit(undefined)
      } finally {
        if (!request.signal.aborted) setPending(false)
      }
    }
    void load()
    return () => request.abort()
  }, [collection, refresh])

  function compare(name: string) {
    setCompared(name)
    window.location.hash = 'compare'
  }

  return (
    <div className='app-shell'>
      <header className='masthead'>
        <a className='wordmark' href='#site'>
          Groupher <b>Icons</b>
        </a>
        <nav aria-label='图标库'>
          {(Object.keys(nav) as Collection[])
            .filter((key) => key !== 'audit' || import.meta.env.DEV)
            .map((key) => (
              <a key={key} href={`#${key}`} aria-current={collection === key ? 'page' : undefined}>
                {nav[key].label}
              </a>
            ))}
        </nav>
        <button
          className='theme-toggle'
          type='button'
          onClick={() => setTheme(theme === 'light' ? 'dark' : 'light')}
        >
          {theme === 'light' ? '深色' : '浅色'}
        </button>
      </header>
      <main className='workspace'>
        <div className='page-heading'>
          <div>
            <h1>{nav[collection].label}</h1>
            <p>{nav[collection].description}</p>
          </div>
          <div className='heading-controls'>
            {(collection === 'site' || collection === 'compare') && (
              <span className='provider-tag'>{selectedProvider}</span>
            )}
            {collection !== 'audit' && (
              <label className='size-control'>
                <span>预览尺寸</span>
                <select value={size} onChange={(event) => setSize(event.target.value as IconSize)}>
                  {(Object.entries(sizes) as [IconSize, number][]).map(([name, pixels]) => (
                    <option value={name} key={name}>
                      {name} · {pixels}px
                    </option>
                  ))}
                </select>
              </label>
            )}
          </div>
        </div>
        {collection === 'site' && (
          <CatalogView key='site' glyphType='site' size={size} audit={audit} onCompare={compare} />
        )}
        {collection === 'logos' && (
          <CatalogView key='logo' glyphType='logo' size={size} audit={audit} onCompare={compare} />
        )}
        <Suspense
          fallback={
            <p className='empty-state' role='status'>
              正在加载…
            </p>
          }
        >
          {collection === 'hub' && <HubView size={size} />}
          {collection === 'compare' && <CompareView key={compared} size={size} name={compared} />}
          {collection === 'audit' && AuditView && (
            <AuditView
              data={audit}
              pending={pending}
              onRefresh={() => setRefresh((value) => value + 1)}
            />
          )}
        </Suspense>
      </main>
    </div>
  )
}
