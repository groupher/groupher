import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, test } from 'vitest'

import * as Icon from '../generated/react/site'
import type { TIconName, TIconProps } from '../generated/types'

const measure = (props: Record<string, unknown>) => {
  const container = document.createElement('div')
  container.innerHTML = renderToStaticMarkup(<Icon.Close {...(props as TIconProps)} />)
  return container.querySelector('svg')!
}

describe('Site component contract', () => {
  test('root SVG uses nominal dimensions and allows CSS and accessibility overrides', () => {
    const svg = measure({
      size: 'lg',
      className: 'size-6',
      style: { width: 32 },
      'aria-hidden': false,
      'aria-label': 'Close',
    })

    expect(svg.getAttribute('width')).toBe('20')
    expect(svg.getAttribute('height')).toBe('20')
    expect(svg.getAttribute('class')).toBe('size-6')
    expect(svg.style.width).toBe('32px')
    expect(svg.getAttribute('aria-label')).toBe('Close')
    expect(svg.getAttribute('aria-hidden')).toBe('false')
  })

  test.each(['toString', '__proto__', 'unknown', 30, null, undefined])(
    'falls back to md for %s and filters unsupported properties',
    (size) => {
      const svg = measure({ size, width: 100, height: 100, weight: 'fill', provider: 'lucide' })
      expect(svg.getAttribute('width')).toBe('16')
      expect(svg.getAttribute('height')).toBe('16')
      for (const attribute of ['size', 'weight', 'provider']) {
        expect(svg.hasAttribute(attribute)).toBe(false)
      }
    },
  )

  test('preserves interactive SVG attributes', async () => {
    const container = document.createElement('div')
    const root = createRoot(container)
    let clicks = 0
    Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true })
    try {
      await act(() =>
        root.render(
          <Icon.Close
            onClick={() => {
              clicks++
            }}
          />,
        ),
      )
      container.querySelector('svg')?.dispatchEvent(new MouseEvent('click', { bubbles: true }))
      expect(clicks).toBe(1)
      await act(() => root.unmount())
    } finally {
      Reflect.deleteProperty(globalThis, 'IS_REACT_ACT_ENVIRONMENT')
    }
  })

  test('keeps aliases while reusing shape implementation', () => {
    expect(Icon.Create).toBe(Icon.Plus)
    expect(Icon.AddMember).toBe(Icon.InviteMember)
    expect(Icon.Bookmark).not.toBe(Icon.Bookmarked)
  })
})

function verifyTypes() {
  const name: TIconName = 'Close'
  const Glyph = Icon[name]
  const widthOverride = { className: 'size-6', width: 60 }
  // @ts-expect-error Width overrides must use CSS.
  const forbiddenWidth = <Glyph {...widthOverride} />
  // @ts-expect-error Height overrides must use CSS.
  const forbiddenHeight = <Glyph height={60} />
  // @ts-expect-error Only a build can select a provider.
  const forbiddenProvider = <Glyph provider='lucide' />
  // @ts-expect-error Only the catalog can select a weight.
  const forbiddenWeight = <Glyph weight='fill' />
  // @ts-expect-error Size must be a supported token.
  const forbiddenSize = <Glyph size='huge' />
  // @ts-expect-error The public API only exposes registered names.
  const unknown = <Icon.MissingIcon />

  return [
    forbiddenWidth,
    forbiddenHeight,
    forbiddenProvider,
    forbiddenWeight,
    forbiddenSize,
    unknown,
  ]
}

void verifyTypes
