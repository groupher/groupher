import * as Icon from '@groupher/icons/site'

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
      return <Icon.SquaresFour className={s.icon} />
    }

    case BUTTON_PREFIX.SORT: {
      return <Icon.ArrowsDownUp className={s.icon} />
    }

    case BUTTON_PREFIX.STATUS: {
      return <Icon.TaskInProgress className={s.icon} />
    }

    default: {
      return null
    }
  }
}
