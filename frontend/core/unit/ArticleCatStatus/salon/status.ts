// import GtdDoneSVG from '@groupher/icons/site/TaskDone'
import GtdDoneSVG from '@groupher/icons/site/Check'
import RejectSVG from '@groupher/icons/site/Prohibit'
import GtdWipSVG from '@groupher/icons/site/TaskInProgress'
import GtdTodoSVG from '@groupher/icons/site/TaskTodo'
import { includes } from 'ramda'

import { COLOR } from '~/const/colors'
import { ARTICLE_CAT, ARTICLE_STATUS } from '~/const/gtd'
import useKanbanBgColors from '~/hooks/useKanbanBgColors'
import useTwBelt from '~/hooks/useTwBelt'
import type { TArticleCat, TArticleStatus } from '~/spec'

export const Icon = {
  Todo: GtdTodoSVG,
  Wip: GtdWipSVG,
  Done: GtdDoneSVG,
  Reject: RejectSVG,
}

type TProps = {
  cat: TArticleCat
  status: TArticleStatus
}

export default function useSalon({ cat, status }: TProps) {
  const { cn, rainbow, rainbowLite } = useTwBelt()
  const [todoColor, wipColor, doneColor] = useKanbanBgColors()

  const statusColor = {
    [ARTICLE_STATUS.BACKLOG]: todoColor,
    [ARTICLE_STATUS.TODO]: todoColor,
    [ARTICLE_STATUS.WIP]: wipColor,
    [ARTICLE_STATUS.DONE]: doneColor,
  }

  const doneColor$ = includes(cat, [ARTICLE_CAT.QA, ARTICLE_CAT.BUG]) ? COLOR.GREEN : doneColor

  return {
    box: cn('align-both size-4 mr-0.5 rounded', rainbowLite(statusColor[status] || COLOR.RED)),
    text: 'text-xs py-1.5',
    tipNote: 'row-center px-1.5 py-0.5 bold-sm',
    todoIcon: cn('size-3 z-10', rainbow(todoColor, 'fill')),
    wipIcon: cn('size-3.5 z-10', rainbow(wipColor, 'fill')),
    doneIcon: cn('size-3 z-10', rainbow(doneColor$, 'fill')),
    rejectIcon: cn('size-3 z-10', rainbow(COLOR.RED, 'fill')),
  }
}
