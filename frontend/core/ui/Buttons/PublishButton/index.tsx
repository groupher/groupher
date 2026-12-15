import ArrowSVG from '@groupher/icons/site/CaretRight'
/*
 * PublishButton
 */
import { type FC, memo } from 'react'

import { ARTICLE_CAT } from '~/const/gtd'
import { POST_CAT_MENU_ITEMS } from '~/const/menu'
import { PUBLISH_MODE } from '~/const/mode'
import useViewingThread from '~/hooks/useViewingThread'
import type { TArticleCat, TPublishMode, TSpace, TTooltipPlacement } from '~/spec'
import Menu from '~/ui/Menu'

import Button from '../Button'
import useSalon from '../salon/publish_button'
import { getText } from './helper'
// import { MORE_MENU } from './constant'
import PostLayout from './PostLayout'
import SidebarHeaderLayout from './SidebarHeaderLayout'

type TProps = {
  text?: string
  mode?: TPublishMode
  fullWidth?: boolean
  onMenuSelect?: (cat: TArticleCat) => void
  menuLeft?: boolean
  offset?: [number, number]
  placement?: TTooltipPlacement
} & TSpace

const PublishButton: FC<TProps> = ({
  text = '',
  mode = PUBLISH_MODE.DEFAULT,
  fullWidth = false,
  placement = 'bottom',
  onMenuSelect = console.log,
  menuLeft: _menuLeft = false,
  offset: _offset = [-5, 5],
  ...spacing
}) => {
  const s = useSalon({ fullWidth, ...spacing })
  const activeThread = useViewingThread()

  const _text = text || getText(activeThread)

  return (
    <div className={s.wrapper}>
      <div className={s.pubBtn}>
        <div className={s.mainBtn}>
          <Button width={fullWidth ? 'w-full' : undefined} space={2.5} noBorder noRightRound>
            {mode === PUBLISH_MODE.DEFAULT && <PostLayout text={_text} />}
            {mode === PUBLISH_MODE.SIDEBAR_LAYOUT_HEADER && <SidebarHeaderLayout text={text} />}
          </Button>
        </div>

        <div className={s.menuBtn}>
          <Menu
            offset={s.menuOffset as [number, number]}
            activeKey={ARTICLE_CAT.IDEA}
            placement={placement}
            items={POST_CAT_MENU_ITEMS}
            onSelect={(item) => onMenuSelect(item.key as TArticleCat)}
            popWidth={48}
          >
            <Button width='w-full' space={0} className={s.arrowBtn} noLeftRound noBorder>
              <ArrowSVG className={s.arrowIcon} />
            </Button>
          </Menu>
        </div>
      </div>
    </div>
  )
}

export default memo(PublishButton)
