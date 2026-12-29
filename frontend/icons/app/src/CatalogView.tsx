import { useMemo, useState } from 'react'

import { logoCategories, logos, matchingGlyph, site, siteCategories } from './catalog'
import CatalogDetail from './CatalogDetail'
import GlyphPreview from './GlyphPreview'
import type { AuditData, GlyphType, IconSize } from './spec'

const pageSize = 144

export default function CatalogView({
  glyphType,
  size,
  audit,
  onCompare,
}: {
  glyphType: GlyphType
  size: IconSize
  audit?: AuditData
  onCompare: (name: string) => void
}) {
  const [query, setQuery] = useState('')
  const [category, setCategory] = useState('')
  const [page, setPage] = useState(1)
  const [selection, setSelection] = useState<string>()
  const entries = glyphType === 'site' ? site : logos
  const categories = glyphType === 'site' ? siteCategories : logoCategories
  const matching = useMemo(
    () =>
      entries.filter(
        (entry) => (!category || entry.category === category) && matchingGlyph(entry, query),
      ),
    [entries, category, query],
  )
  const selected = entries.find((entry) => entry.name === selection)

  return (
    <div className={`catalog-layout${selected ? ' has-detail' : ''}`}>
      <section>
        <div className='filter-bar'>
          <label className='search-field'>
            <span>搜索</span>
            <input
              type='search'
              placeholder='名称、关键词或来源别名'
              value={query}
              onChange={(event) => {
                setQuery(event.target.value)
                setPage(1)
              }}
            />
          </label>
          <label className='select-field'>
            <span>分类</span>
            <select
              value={category}
              onChange={(event) => {
                setCategory(event.target.value)
                setPage(1)
              }}
            >
              <option value=''>所有分类</option>
              {categories.map((name) => (
                <option key={name}>{name}</option>
              ))}
            </select>
          </label>
        </div>
        <p className='result-count' aria-live='polite'>
          {matching.length} 个结果
        </p>
        <div className='glyph-grid'>
          {matching.slice(0, pageSize * page).map((entry) => (
            <button
              className='glyph-card'
              type='button'
              key={entry.name}
              aria-pressed={selection === entry.name}
              onClick={() => setSelection(entry.name)}
            >
              <span className='glyph-stage'>
                <GlyphPreview entry={entry} size={size} />
              </span>
              <strong>{entry.name}</strong>
              <span className='muted'>{entry.category}</span>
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
      {selected && (
        <CatalogDetail
          entry={selected}
          size={size}
          audit={audit}
          onCompare={onCompare}
          onClose={() => setSelection(undefined)}
        />
      )}
    </div>
  )
}
