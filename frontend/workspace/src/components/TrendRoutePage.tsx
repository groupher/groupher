import type { TWorkspaceTrendOverview } from '@workspace/server/trend'

import WebOverview from '~/unit/DsbThread/Analysis/WebOverview'

import TrendLayout from './layouts/TrendLayout'

type TProps = {
  overview: TWorkspaceTrendOverview
}

export default function TrendRoutePage({ overview }: TProps) {
  return (
    <TrendLayout>
      <WebOverview community={overview.community} data={overview.data} />
    </TrendLayout>
  )
}
