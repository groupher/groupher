import BugSVG from '@groupher/icons/artwork/ColorBug'
import LightSVG from '@groupher/icons/artwork/ColorLight'
import DiscussSVG from '@groupher/icons/site/Discussion'
import QuestionSVG from '@groupher/icons/site/Question'

import { ARTICLE_CAT } from '~/const/gtd'

export enum SUB_MENU {
  EDIT = 'edit',
  BODY = 'body',
  SLUG = 'slug',
  CATEGORY = 'category',
  TAGS = 'tags',
  PIN = 'pin',
  LOCK = 'lock',
  MERGE = 'merge',
  ARCHIVE = 'archive',
  DELETE = 'delete',
  HISTORY = 'history',
}

export const ICON = {
  // cat
  [ARTICLE_CAT.IDEA]: LightSVG,
  [ARTICLE_CAT.QA]: QuestionSVG,
  [ARTICLE_CAT.BUG]: BugSVG,
  [ARTICLE_CAT.DISCUSSION]: DiscussSVG,
}
