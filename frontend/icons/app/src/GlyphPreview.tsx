import { brandGlyphs, sizes, systemGlyphs } from './catalog'
import type { GlyphEntry, IconSize } from './spec'

export default function GlyphPreview({ entry, size }: { entry: GlyphEntry; size: IconSize }) {
  if (entry.glyphType === 'site') {
    const Glyph = systemGlyphs[entry.name as keyof typeof systemGlyphs]
    return Glyph ? <Glyph size={size} aria-hidden='true' /> : <span className='muted'>未生成</span>
  }
  const Glyph = brandGlyphs[entry.name as keyof typeof brandGlyphs]
  return Glyph ? (
    <Glyph aria-hidden='true' width={sizes[size]} height={sizes[size]} className='brand-preview' />
  ) : (
    <span className='muted'>未登记</span>
  )
}
