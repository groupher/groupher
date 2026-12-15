import {
  DEV_LOGOS,
  getDevLogoFilePath,
  getDevLogoSrc,
  getIconFilePath,
  PROVIDERS,
} from '@groupher/icons/iconhub'
import { useEffect, useMemo, useRef, useState } from 'react'
import hub from 'virtual:gallery-sources/hub'
import hubSources from 'virtual:gallery-sources/hubSources'

import { sizes } from './catalog'
import CopyCode from './CopyCode'
import { hubPreviewUrl } from './hub-preview'
import MaskPreview from './MaskPreview'
import type { HubEntry, IconSize } from './spec'

type HubProvider = (typeof PROVIDERS)[number] | 'dev'
const devEntries = DEV_LOGOS.map((name) => ({
  name,
  provider: 'dev',
  url: getDevLogoSrc(getDevLogoFilePath(name)),
}))
const pageSize = 108

export default function HubView({ size }: { size: IconSize }) {
  const [query, setQuery] = useState('')
  const [provider, setProvider] = useState<HubProvider>(PROVIDERS[0])
  const [page, setPage] = useState(1)
  const [selected, setSelected] = useState<HubEntry | (typeof devEntries)[number]>()
  const matching = useMemo(
    () =>
      (provider === 'dev'
        ? devEntries
        : (hub[provider] ?? []).map(([name, bytes]) => ({
            provider,
            name,
            bytes,
            url: hubPreviewUrl(provider, name),
          }))
      ).filter((entry) => entry.name.includes(query.trim().toLowerCase())),
    [provider, query],
  )
  const source = hubSources[provider]
  const panel = useRef<HTMLElement>(null)
  useEffect(() => {
    if (selected && window.matchMedia('(max-width: 780px)').matches)
      panel.current?.scrollIntoView({ block: 'start' })
  }, [selected])
  const snippet =
    selected?.provider === 'dev'
      ? `import MarkerRender from '~/render/MarkerRender'\n\n<MarkerRender value={{ type: 'ICON', provider: 'dev', name: '${selected.name}', src: '${getDevLogoFilePath(selected.name as (typeof DEV_LOGOS)[number])}' }} />`
      : selected &&
        `import IconHub from '~/ui/IconHub'\n\n<IconHub provider="${selected.provider}" icon="${selected.name}" />`
  return (
    <div className={`catalog-layout${selected ? ' has-detail' : ''}`}>
      <section>
        <div className='filter-bar'>
          <label className='search-field'>
            <span>搜索自选图标</span>
            <input
              type='search'
              placeholder='例如 file-text'
              value={query}
              onChange={(event) => {
                setQuery(event.target.value)
                setPage(1)
              }}
            />
          </label>
          <label className='select-field'>
            <span>Provider</span>
            <select
              value={provider}
              onChange={(event) => {
                setProvider(event.target.value as HubProvider)
                setSelected(undefined)
                setPage(1)
              }}
            >
              {[...PROVIDERS, 'dev'].map((name) => (
                <option key={name}>{name}</option>
              ))}
            </select>
          </label>
        </div>
        <p className='result-count' aria-live='polite'>
          {matching.length} 个结果
        </p>
        {source && (
          <p className='attribution'>
            {source.package} {source.version} · <a href={source.noticeUrl}>{source.license}</a>
          </p>
        )}
        <div className='glyph-grid'>
          {matching.slice(0, pageSize * page).map((entry) => (
            <button
              className='glyph-card'
              type='button'
              key={entry.name}
              aria-pressed={entry.name === selected?.name}
              onClick={() => setSelected(entry)}
            >
              <span className='glyph-stage'>
                {entry.provider === 'dev' ? (
                  <img
                    src={entry.url}
                    width={sizes[size]}
                    height={sizes[size]}
                    alt=''
                    loading='lazy'
                  />
                ) : (
                  <MaskPreview url={entry.url} pixels={sizes[size]} />
                )}
              </span>
              <strong>{entry.name}</strong>
            </button>
          ))}
        </div>
        {!matching.length && <p className='empty-state'>没有与当前筛选条件匹配的图标。</p>}
        {matching.length > pageSize * page && (
          <button className='more-button' type='button' onClick={() => setPage(page + 1)}>
            加载更多
          </button>
        )}
      </section>
      {selected && snippet && (
        <aside ref={panel} className='catalog-detail' aria-label={`${selected.name} 详情`}>
          <div className='detail-heading'>
            <div>
              <small>{selected.provider}</small>
              <h2>{selected.name}</h2>
            </div>
            <button type='button' className='subtle' onClick={() => setSelected(undefined)}>
              关闭
            </button>
          </div>
          <dl className='facts'>
            <div>
              <dt>保存路径</dt>
              <dd>
                <code>
                  {selected.provider === 'dev'
                    ? getDevLogoFilePath(selected.name as (typeof DEV_LOGOS)[number])
                    : getIconFilePath(
                        selected.provider as (typeof PROVIDERS)[number],
                        selected.name,
                      )}
                </code>
              </dd>
            </div>
            <div>
              <dt>原始 SVG</dt>
              <dd>{'bytes' in selected ? `${selected.bytes} B` : '未测'}</dd>
            </div>
          </dl>
          <CopyCode
            label='CDN 地址'
            value={
              selected.provider === 'dev'
                ? `https://icons.groupher.com${getDevLogoFilePath(selected.name as (typeof DEV_LOGOS)[number]).replace(/^\/icons\//, '/')}`
                : `https://icons.groupher.com/${selected.provider}/${selected.name}.svg`
            }
          />
          <CopyCode key={`${selected.provider}/${selected.name}`} value={snippet} />
        </aside>
      )}
    </div>
  )
}
