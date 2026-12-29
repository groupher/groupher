import BugSVG from '@groupher/icons/artwork/ColorBug'
import LightSVG from '@groupher/icons/artwork/ColorLight'
// sort
import * as Icon from '@groupher/icons/site'

import MENU from '~/const/menu'
import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fill } = useTwBelt()

  return {
    wrapper: 'align-both size-5 mr-1',
    icon: cn('size-3.5', fill('digest')),
  }
}

export const ICONS = {
  [MENU.TODO]: Icon.TaskTodo,
  [MENU.WIP]: Icon.TaskInProgress,
  [MENU.DONE]: Icon.Check,

  [MENU.PUBLISH]: Icon.PaperPlaneTilt,
  [MENU.UPVOTE]: Icon.ArrowFatUp,
  [MENU.VIEWS]: Icon.Eye,
  [MENU.COMMENT]: Icon.ChatCircle,
  [MENU.IDEA]: LightSVG,
  [MENU.BUG]: BugSVG,
  [MENU.CLOSE]: Icon.Prohibit,
  [MENU.HELP]: Icon.Question,
  [MENU.DISCUSSION]: Icon.More,
}
