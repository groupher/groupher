import BugSVG from '@groupher/icons/artwork/ColorBug'
import LightSVG from '@groupher/icons/artwork/ColorLight'
import * as Icon from '@groupher/icons/site'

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
  [ARTICLE_CAT.QA]: Icon.Question,
  [ARTICLE_CAT.BUG]: BugSVG,
  [ARTICLE_CAT.DISCUSSION]: Icon.Discussion,
}
