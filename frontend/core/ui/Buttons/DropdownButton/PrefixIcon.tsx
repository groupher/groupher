import SortSVG from '@groupher/icons/site/ArrowsDownUp'
import CategorySVG from '@groupher/icons/site/SquaresFour'
import WipSVG from '@groupher/icons/site/TaskInProgress'

import BUTTON_PREFIX from '~/const/button_prefix'
import type { TButtonPrefix } from '~/spec'

import useSalon from '../salon/dropdown_button/prefix_icon'

type TProps = {
  type: TButtonPrefix | null
}

export default function PrefixIcon({ type }: TProps) {
  const s = useSalon()

  switch (type) {
    case BUTTON_PREFIX.CATEGORY: {
      return <CategorySVG className={s.icon} />
    }

    case BUTTON_PREFIX.SORT: {
      return <SortSVG className={s.icon} />
    }

    case BUTTON_PREFIX.STATUS: {
      return <WipSVG className={s.icon} />
    }

    default: {
      return null
    }
  }
}
