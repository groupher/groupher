import BugSVG from '@groupher/icons/artwork/ColorBug'
import LightSVG from '@groupher/icons/artwork/ColorLight'
import * as Icon from '@groupher/icons/site'

import useTwBelt from '~/hooks/useTwBelt'

type TProps = {
  smaller: boolean
}

export default function useSalon({ smaller }: TProps) {
  const { cn, fg, fill } = useTwBelt()

  return {
    wrapper: cn('row-center px-1.5 py-0.5 bold', smaller ? 'text-xs' : 'text-sm', fg('digest')),
    text: 'mt-px',
    iconBox: 'align-both size-4 mr-0.5',
    icon: cn('size-3.5', fill('digest')),
    iconReject: cn('size-3', fill('rainbow.red')),
  }
}

export const StatusGlyph = {
  REJECT: Icon.Prohibit,
  IDEA: LightSVG,
  BUG: BugSVG,
  QA: Icon.Question,
  DISCUSSION: Icon.ChatCenteredDots,
}
