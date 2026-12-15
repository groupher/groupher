import { getDevLogoFilePath, getDevLogoSrc, getIconFilePath } from '@groupher/icons/iconhub'
import { render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import { MARKER } from '~/const/marker'
import type { TMarkerIconValue } from '~/spec'

import IconNode from './IconNode'

vi.mock('~/ui/IconHub/salon', () => ({
  default: () => ({ wrapper: 'marker-wrapper', icon: 'marker-mask' }),
}))

const props = { size: 5, iconColorClass: 'bg-title', strokeIconClass: 'text-title' }
const canonicalFile: TMarkerIconValue = {
  type: MARKER.ICON,
  provider: 'phosphor',
  name: 'file-text',
  src: getIconFilePath('phosphor', 'file-text'),
}

describe('document Marker identity', () => {
  it('uses the same local Phosphor glyph for the default and an explicit identical selection', () => {
    const result = render(<IconNode value={canonicalFile} {...props} color='#112233' />)
    const glyph = result.container.querySelector('svg')
    expect(glyph).toHaveStyle({ width: '20px', height: '20px', color: '#112233' })
    result.rerender(<IconNode value={structuredClone(canonicalFile)} {...props} />)
    expect(result.container.querySelector('svg path')).toBeInTheDocument()
  })

  it('preserves the selected provider when another library also has file-text', () => {
    const svg = getIconFilePath('lucide', 'file-text')
    render(<IconNode value={{ ...canonicalFile, provider: 'lucide', src: svg }} {...props} />)
    const mask = screen.getByTestId('icon-hub').firstElementChild as HTMLElement
    expect(mask.style.maskImage).toBe(`url("${svg}")`)
  })

  it('preserves dev image identity independently from fixed brand Logos', () => {
    const src = getDevLogoFilePath('github')
    const { container } = render(
      <IconNode value={{ ...canonicalFile, provider: 'dev', name: 'github', src }} {...props} />,
    )
    expect(container.querySelector('img')).toHaveAttribute('src', getDevLogoSrc(src))
    expect(container.querySelector('svg')).toBeNull()
  })
})
