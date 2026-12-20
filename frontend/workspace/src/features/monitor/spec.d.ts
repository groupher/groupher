import type { ResultOf } from '@graphql-typed-document-node/core'

import type { communityApiObservation } from './queries'

export type TApiObservationDetail = NonNullable<
  ResultOf<typeof communityApiObservation>['communityApiObservation']
>
export type TApiRecord = TApiObservationDetail['record']
export type TRecordType = 'REQUESTS' | 'DECISIONS'
export type TRecordPanelTab = 'overview' | 'raw' | 'related'
