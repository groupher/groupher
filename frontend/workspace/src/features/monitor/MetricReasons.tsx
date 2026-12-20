import type { ApiMetricReason } from '~/graphql/generated/enums'
import useTrans from '~/hooks/useTrans'

import { metricReasonLabels } from './metric-reasons'
import useSalon from './salon/api'

export default function MetricReasons({ reasons }: { reasons: readonly ApiMetricReason[] }) {
  const s = useSalon()
  const { t } = useTrans()
  if (!reasons.length) return null
  return (
    <p className={s.note}>
      {[...new Set(reasons)].map((reason) => t(metricReasonLabels[reason])).join(' · ')}
    </p>
  )
}
