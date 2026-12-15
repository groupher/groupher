import { useEffect, useRef } from 'react'
import providers from 'virtual:gallery-sources/providers'

import { jsxFor } from './catalog'
import CopyCode from './CopyCode'
import type { AuditData, GlyphEntry, IconSize } from './spec'
import ThemePreview from './ThemePreview'

export default function CatalogDetail({
  entry,
  size,
  audit,
  onCompare,
  onClose,
}: {
  entry: GlyphEntry
  size: IconSize
  audit?: AuditData
  onCompare: (name: string) => void
  onClose: () => void
}) {
  const panel = useRef<HTMLElement>(null)
  useEffect(() => {
    if (window.matchMedia('(max-width: 780px)').matches)
      panel.current?.scrollIntoView({ block: 'start' })
  }, [entry.name])
  const refs =
    audit?.usage.status === 'current' &&
    audit.usage.value.references.filter(
      (ref) =>
        !ref.test &&
        ref.name === entry.name &&
        ref.classification === (entry.glyphType === 'site' ? 'system' : 'brand'),
    )
  const resourcePath =
    entry.glyphType === 'site' ? `/site/${entry.name.toLowerCase()}.svg` : entry.resourcePath
  const cdnUrl = resourcePath && `https://icons.groupher.com${resourcePath}`
  const cost = audit?.coverage.status === 'current' ? audit.coverage.value.providers : undefined
  return (
    <aside ref={panel} className='catalog-detail' aria-label={`${entry.name} 详情`}>
      <div className='detail-heading'>
        <div>
          <small>{entry.category}</small>
          <h2>{entry.name}</h2>
        </div>
        <button className='subtle' type='button' onClick={onClose}>
          关闭
        </button>
      </div>
      <ThemePreview entry={entry} size={size} />
      {entry.description && <p>{entry.description}</p>}
      {entry.pair && (
        <p className='muted'>
          状态配对 <strong>{entry.pair}</strong>
          {entry.filled ? ' · Fill' : ''}
        </p>
      )}
      {entry.keywords && (
        <p className='keywords'>
          {entry.keywords.map((keyword) => (
            <span key={keyword}>{keyword}</span>
          ))}
        </p>
      )}
      {entry.glyphType === 'logo' && (
        <dl className='facts'>
          <div>
            <dt>来源</dt>
            <dd>{entry.source || '待复核'}</dd>
          </div>
          <div>
            <dt>许可</dt>
            <dd>
              {entry.noticeUrl ? (
                <a href={entry.noticeUrl}>{entry.license}</a>
              ) : (
                entry.license || '待复核'
              )}
            </dd>
          </div>
          {Boolean(entry.variants?.length) && (
            <div>
              <dt>变体</dt>
              <dd>{entry.variants?.join('、')}</dd>
            </div>
          )}
        </dl>
      )}
      <CopyCode key={entry.name + size} value={jsxFor(entry, size)} />
      {cdnUrl && (
        <>
          <CopyCode label='CDN 地址' value={cdnUrl} />
          <CopyCode label='HTML' value={`<img src="${cdnUrl}" alt="" />`} />
        </>
      )}
      {entry.glyphType === 'site' && (
        <CopyCode
          label='Lit'
          value={`import { html } from 'lit'
import { unsafeSVG } from 'lit/directives/unsafe-svg.js'
import svg from '@groupher/icons/svg/site/${entry.name}.svg?raw'

html\`<span aria-hidden="true">\${unsafeSVG(svg)}</span>\``}
        />
      )}
      {entry.glyphType === 'site' && (
        <section className='detail-block'>
          <div className='inline-heading'>
            <h3>图形与资源</h3>
            <button type='button' className='subtle' onClick={() => onCompare(entry.name)}>
              对比 Provider
            </button>
          </div>
          <dl className='facts'>
            {providers.map((provider) => {
              const raw = provider.entries.find((glyph) => glyph.name === entry.name)
              const measured = cost?.[provider.name]?.entries?.find(
                (glyph) => glyph.name === entry.name,
              )
              return (
                <div key={provider.name}>
                  <dt>{provider.name}</dt>
                  <dd>
                    {raw?.mapping ?? '未映射'} ·{' '}
                    {raw?.bytes === undefined ? '未测' : `${raw.bytes} B 原始 SVG`}
                  </dd>
                  {measured?.componentGzipBytes !== undefined && (
                    <dd className='muted'>
                      生成组件 {measured.componentGzipBytes} B gzip /{' '}
                      {measured.componentBrotliBytes} B Brotli
                    </dd>
                  )}
                </div>
              )
            })}
          </dl>
        </section>
      )}
      <section className='detail-block'>
        <h3>引用</h3>
        {refs ? (
          <>
            <p className='muted'>{refs.length} 处静态记录</p>
            <ul className='reference-list'>
              {refs.slice(0, 40).map(({ file, line, column, use, consumers }) => (
                <li key={`${file}:${line}:${column}:${use}`}>
                  <code>
                    {file}:{line}
                  </code>
                  <small>{consumers?.join(' · ') || use}</small>
                </li>
              ))}
            </ul>
            {refs.length > 40 && <p className='muted'>显示前 40 条，完整记录见 Audit。</p>}
          </>
        ) : (
          <p className='muted'>
            {!audit && import.meta.env.DEV ? (
              <a href='#audit'>在 Audit 加载内部引用报告</a>
            ) : audit?.usage.status === 'stale' ? (
              '引用报告已过期。'
            ) : (
              '当前环境没有可用的内部引用报告。'
            )}
          </p>
        )}
      </section>
    </aside>
  )
}
