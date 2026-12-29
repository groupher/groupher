import { expect, it } from 'vitest'

import { expectSvgHydration } from '../../../../../config/test/expectSvgHydration'
import TrendChart from './index'
import { testPoints } from './testPoints'

it('hydrates two populated charts with two distinct curves and local area gradients', async () => {
  const props = { points: testPoints, title: 'Traffic', viewsLabel: 'Views', visitsLabel: 'Visits' }
  const svgs = await expectSvgHydration(
    <>
      <TrendChart {...props} />
      <TrendChart {...props} />
    </>,
    2,
    4,
  )

  for (const svg of svgs) {
    const curves = [...svg.querySelectorAll('path[fill="none"]')].map((path) =>
      path.getAttribute('d'),
    )
    expect(curves).toHaveLength(2)
    expect(new Set(curves).size).toBe(2)
    expect(svg.querySelectorAll('linearGradient')).toHaveLength(2)
    expect(svg.querySelectorAll('path[fill^="url(#"]')).toHaveLength(2)
    expect(svg.querySelectorAll('text')).toHaveLength(4)
  }
})
