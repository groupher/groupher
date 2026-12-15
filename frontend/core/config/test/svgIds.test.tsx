import JP from '@groupher/icons/artwork/nation/JP'
import SG from '@groupher/icons/artwork/nation/SG'
import US from '@groupher/icons/artwork/nation/US'
import { type ComponentType, useId } from 'react'
import { expect, it } from 'vitest'

import Bad from '../../unit/DocThread/FeedbackFooter/salon/Bad2SVG'
import { expectSvgHydration } from './expectSvgHydration'

const logos = import.meta.glob<{ default: ComponentType }>(
  '../../../icons/generated/react/logos/entries/*.tsx',
  {
    eager: true,
  },
)

it('hydrates repeated flags and logos with unique SVG definitions and local references', async () => {
  const icons = Object.entries({
    JP,
    SG,
    US,
    Bad,
    ...Object.fromEntries(Object.entries(logos).map(([path, module]) => [path, module.default])),
  })
  expect(Object.keys(logos).length).toBeGreaterThan(0)
  const svgs = await expectSvgHydration(
    <>
      {icons.map(([path, Glyph]) => (
        <div key={path}>
          <Glyph />
          <Glyph />
        </div>
      ))}
    </>,
    icons.length * 2,
  )
  for (const selector of ['clipPath', 'marker', 'linearGradient']) {
    expect(
      svgs.some((svg) => svg.querySelector(selector)),
      selector,
    ).toBe(true)
  }
})

function ReferenceFixture() {
  const id = useId()
  return (
    <svg viewBox='0 0 8 8'>
      <defs>
        <linearGradient id={`${id}-gradient`} />
        <clipPath id={`${id}-clip`}>
          <circle cx='4' cy='4' r='4' />
        </clipPath>
        <path id={`${id}-shape`} d='M0 0h8v8H0z' />
      </defs>
      <use
        href={`#${id}-shape`}
        style={{ fill: `url("#${id}-gradient")`, clipPath: `url(#${id}-clip)` }}
      />
    </svg>
  )
}

it('validates href and every CSS URL on repeated SVG instances', async () => {
  await expectSvgHydration(
    <>
      <ReferenceFixture />
      <ReferenceFixture />
    </>,
    2,
    6,
  )
})
