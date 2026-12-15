import { expect, it } from 'vitest'

import { expectSvgHydration } from '../../../../../../../core/config/test/expectSvgHydration'
import ImportLine from '../../dashboard_intros/import_tab/Line'
import CurveLine1 from './CurveLine1'
import CurveLine2 from './CurveLine2'
import CurveLine3 from './CurveLine3'
import CurveLine4 from './CurveLine4'

it('hydrates duplicate instances of all decorative gradient lines', async () => {
  const lines = Object.entries({ CurveLine1, CurveLine2, CurveLine3, CurveLine4, ImportLine })
  const svgs = await expectSvgHydration(
    <>
      {lines.map(([name, Line]) => (
        <div key={name}>
          <Line />
          <Line />
        </div>
      ))}
    </>,
    lines.length * 2,
    lines.length * 2,
  )
  for (const svg of svgs) {
    expect(svg.querySelector('path[stroke^="url(#"]')).not.toBeNull()
    expect(svg.querySelector('linearGradient')).not.toBeNull()
  }
})
