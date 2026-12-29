import GlyphPreview from './GlyphPreview'
import type { GlyphEntry, IconSize } from './spec'

export default function ThemePreview({ entry, size }: { entry: GlyphEntry; size: IconSize }) {
  return (
    <div className='theme-pair'>
      <div className='theme-example' data-tone='light'>
        <GlyphPreview entry={entry} size={size} />
        <span>浅色</span>
      </div>
      <div className='theme-example' data-tone='dark'>
        <GlyphPreview entry={entry} size={size} />
        <span>深色</span>
      </div>
    </div>
  )
}
