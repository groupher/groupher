import { useState } from 'react'
import providers from 'virtual:gallery-sources/providers'

import { matchingGlyph, selectedProvider, site, sizes } from './catalog'
import MaskPreview from './MaskPreview'
import type { IconSize } from './spec'

export default function CompareView({ name, size }: { name?: string; size: IconSize }) {
  const [query, setQuery] = useState('')
  const [selection, setSelection] = useState(name)
  const matching = site.filter((entry) => matchingGlyph(entry, query))
  const selected = matching.find((entry) => entry.name === selection) ?? matching[0]
  const pair = site.find(({ name }) => name === selected?.pair)

  return (
    <section>
      <div className='filter-bar'>
        <label className='search-field'>
          <span>搜索系统图标</span>
          <input type='search' value={query} onChange={(event) => setQuery(event.target.value)} />
        </label>
        <label className='select-field'>
          <span>语义</span>
          <select
            value={selected?.name ?? ''}
            onChange={(event) => setSelection(event.target.value)}
          >
            {!matching.length && <option value=''>无结果</option>}
            {matching.map(({ name }) => (
              <option key={name}>{name}</option>
            ))}
          </select>
        </label>
      </div>
      <div className='provider-grid'>
        {providers.map((provider) => {
          const current = provider.entries.find((entry) => entry.name === selected?.name)
          const alternate = provider.entries.find((entry) => entry.name === pair?.name)
          return (
            <article className='provider-card' key={provider.name}>
              <div className='provider-title'>
                <h2>{provider.name}</h2>
                {selectedProvider === provider.name && <span>当前</span>}
              </div>
              <p className='muted'>
                {provider.package} {provider.version} ·{' '}
                {provider.noticeUrl ? (
                  <a href={provider.noticeUrl}>{provider.license}</a>
                ) : (
                  provider.license
                )}
              </p>
              <label className='coverage-bar'>
                覆盖 {provider.covered} / {provider.total}
                <progress value={provider.covered} max={Math.max(provider.total, 1)} />
              </label>
              <div className='compare-samples'>
                {selected && (
                  <div>
                    <div className='compare-stage'>
                      {current?.url ? (
                        <MaskPreview url={current.url} pixels={sizes[size]} />
                      ) : (
                        <span className='muted'>缺失</span>
                      )}
                    </div>
                    <strong>{selected.name}</strong>
                    <small>
                      {current?.mapping ?? '未映射'} ·{' '}
                      {current?.bytes === undefined ? '未测' : `${current.bytes} B`}
                    </small>
                  </div>
                )}
                {pair && (
                  <div>
                    <div className='compare-stage'>
                      {alternate?.url ? (
                        <MaskPreview url={alternate.url} pixels={sizes[size]} />
                      ) : (
                        <span className='muted'>缺失</span>
                      )}
                    </div>
                    <strong>{pair.name}</strong>
                    <small>
                      {alternate?.mapping ?? '未映射'} ·{' '}
                      {alternate?.bytes === undefined ? '未测' : `${alternate.bytes} B`}
                    </small>
                  </div>
                )}
              </div>
              {provider.covered < provider.total && (
                <details className='missing-list'>
                  <summary>查看缺项</summary>
                  <p>
                    {provider.entries
                      .filter(({ status }) => status !== 'covered')
                      .map(({ name }) => name)
                      .join('、')}
                  </p>
                </details>
              )}
            </article>
          )
        })}
      </div>
    </section>
  )
}
