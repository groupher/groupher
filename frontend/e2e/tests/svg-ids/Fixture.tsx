import { useEffect, useState } from 'react'

import TrendChart from '../../../core/unit/DsbThread/Analysis/WebOverview/TrendChart'
import { testPoints } from '../../../core/unit/DsbThread/Analysis/WebOverview/TrendChart/testPoints'
import CurveLine1 from '../../../landing/src/widgets/Landing/salon/compare_dev/bg_shapes/CurveLine1'
import CurveLine2 from '../../../landing/src/widgets/Landing/salon/compare_dev/bg_shapes/CurveLine2'
import CurveLine3 from '../../../landing/src/widgets/Landing/salon/compare_dev/bg_shapes/CurveLine3'
import CurveLine4 from '../../../landing/src/widgets/Landing/salon/compare_dev/bg_shapes/CurveLine4'
import ImportLine from '../../../landing/src/widgets/Landing/salon/dashboard_intros/import_tab/Line'

export default function Fixture() {
  const [hydrated, setHydrated] = useState(false)
  useEffect(() => setHydrated(true), [])
  const props = { points: testPoints, title: 'Traffic', viewsLabel: 'Views', visitsLabel: 'Visits' }
  const lines = Object.entries({ CurveLine1, CurveLine2, CurveLine3, CurveLine4, ImportLine })

  return (
    <main data-hydrated={hydrated}>
      <section aria-label='TrendChart'>
        <TrendChart {...props} />
        <TrendChart {...props} />
      </section>
      {lines.map(([name, Line]) => (
        <section aria-label={name} key={name}>
          <Line />
          <Line />
        </section>
      ))}
    </main>
  )
}
