import BugSVG from '@groupher/icons/artwork/ColorBug'
import LightSVG from '@groupher/icons/artwork/ColorLight'
// sort
import UpvoteSVG from '@groupher/icons/site/ArrowFatUp'
import CommentSVG from '@groupher/icons/site/ChatCircle'
import GtdDoneSVG from '@groupher/icons/site/Check'
import ViewSVG from '@groupher/icons/site/Eye'
import OtherSVG from '@groupher/icons/site/More'
import PublishSVG from '@groupher/icons/site/PaperPlaneTilt'
import RejectSVG from '@groupher/icons/site/Prohibit'
import QuestionSVG from '@groupher/icons/site/Question'
import GtdWipSVG from '@groupher/icons/site/TaskInProgress'
import GtdTodoSVG from '@groupher/icons/site/TaskTodo'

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
  [MENU.TODO]: GtdTodoSVG,
  [MENU.WIP]: GtdWipSVG,
  [MENU.DONE]: GtdDoneSVG,

  [MENU.PUBLISH]: PublishSVG,
  [MENU.UPVOTE]: UpvoteSVG,
  [MENU.VIEWS]: ViewSVG,
  [MENU.COMMENT]: CommentSVG,
  [MENU.IDEA]: LightSVG,
  [MENU.BUG]: BugSVG,
  [MENU.CLOSE]: RejectSVG,
  [MENU.HELP]: QuestionSVG,
  [MENU.DISCUSSION]: OtherSVG,
}
