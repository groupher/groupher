import { COMMUNITY_LAYOUT } from '~/const/layout'
import type { TCommunityLayout } from '~/spec'
import SearchBox from '~/ui/SearchBox'

import useSalon from './salon/search_box_view'

type TProps = {
  communityLayout: TCommunityLayout
}

export default function SearchBoxView({ communityLayout }: TProps) {
  const s = useSalon()

  if (communityLayout === COMMUNITY_LAYOUT.SIDEBAR) {
    return (
      <div className={s.wrapper}>
        <SearchBox />
      </div>
    )
  }

  if (communityLayout === COMMUNITY_LAYOUT.CLASSIC) {
    return (
      <div className={s.wrapper}>
        <SearchBox right={-4} />
      </div>
    )
  }

  if (communityLayout === COMMUNITY_LAYOUT.HERO) {
    return (
      <div className={s.wrapper}>
        <SearchBox right={6} />
      </div>
    )
  }

  return null
}
