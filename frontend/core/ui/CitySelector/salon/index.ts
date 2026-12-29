import AUSVG from '@groupher/icons/artwork/nation/AU'
import CASVG from '@groupher/icons/artwork/nation/CA'
import DESVG from '@groupher/icons/artwork/nation/DE'
import ENSVG from '@groupher/icons/artwork/nation/EN'
import JPSVG from '@groupher/icons/artwork/nation/JP'
import SGSVG from '@groupher/icons/artwork/nation/SG'
import THSVG from '@groupher/icons/artwork/nation/TH'
import USSVG from '@groupher/icons/artwork/nation/US'

import useTwBelt from '~/hooks/useTwBelt'
import type { TSpace } from '~/spec'

export { cn } from '~/css'

type TProps = {} & TSpace

export default function useSalon({ ...spacing }: TProps) {
  const { cn, margin, br, fg } = useTwBelt()

  return {
    wrapper: cn('row wrap w-full gap-x-3.5 gap-y-3', margin(spacing)),
    box: cn(
      'align-both text-sm border gap-x-1.5 pointer rounded-md py-0.5 px-3.5',
      `hover:${br('digest')}`,
      fg('digest'),
      br('divider'),
    ),
    boxActive: cn(br('digest'), fg('title')),
    moreBtn: cn('px-3.5 text-sm pointer', `hover:${fg('title')}`, fg('digest')),
    inputLabel: cn('mt-2 text-sm', fg('digest')),
    flag: cn('size-3.5 border', br('divider')),
  }
}

export const FLAGS = {
  US: USSVG,
  EN: ENSVG,
  DE: DESVG,

  JP: JPSVG,

  CA: CASVG,
  AU: AUSVG,
  TH: THSVG,

  SG: SGSVG,
}
