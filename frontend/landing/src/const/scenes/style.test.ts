import { describe, expect, it } from 'vitest'

import { sceneBackground } from './style'

describe('Landing Scene background serialization', () => {
  it('keeps a section transparent when it inherits the page surface', () => {
    expect(sceneBackground({ type: 'inherit' })).toBe('transparent')
    expect(sceneBackground({ type: 'none' })).toBe('none')
  })

  it('supports the existing page token at the end of an alpha gradient', () => {
    expect(
      sceneBackground({
        type: 'gradient',
        angle: 180,
        stops: [
          {
            offset: 0,
            color: { type: 'oklch', lightness: 0.94, chroma: 0.03, hue: 303, alpha: 0.3 },
          },
          { offset: 1, color: { type: 'token', name: 'pageBg' } },
        ],
      }),
    ).toBe('linear-gradient(180deg, oklch(0.94 0.03 303 / 0.3) 0%, var(--color-pageBg) 100%)')
  })

  it('rejects CSS injection through scene assets and colors', () => {
    expect(() => sceneBackground({ type: 'image', asset: '/landing/a.webp");color:red' })).toThrow()
    expect(() =>
      sceneBackground({ type: 'solid', color: { type: 'hex', value: '#fff; color:red' } }),
    ).toThrow()
  })
})
