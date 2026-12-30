import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import OverflowMarqueeText from '~/ui/OverflowMarqueeText'
import Tooltip from '~/ui/Tooltip'

import { SIDE_TREE_GROUP_MENU_ACTION } from '../constant'
import useSalon from '../salon/group/group_menu'
import type { TSideTreeGroupMenuAction } from '../spec'
import useMirrorLabels from '../useMirrorLabels'

type TProps = {
  coveredByAncestor?: boolean
  inCover?: boolean
  open?: boolean
  onSelect: (action: TSideTreeGroupMenuAction) => void
  onOpenChange?: (open: boolean) => void
}

const GroupMenu: FC<TProps> = ({
  coveredByAncestor = false,
  inCover = false,
  open = false,
  onSelect,
  onOpenChange,
}) => {
  const s = useSalon({ active: open })
  const { t } = useTrans()
  const mirror = useMirrorLabels()
  const coverActionTitle = t(
    inCover
      ? 'dsb.cms.docs.side_tree.menu.remove_from_cover'
      : 'dsb.cms.docs.side_tree.menu.add_to_cover',
  )
  const CoverActionIcon = inCover ? Icon.CalendarSlash : Icon.CalendarPlus

  return (
    <Tooltip
      placement='bottom-end'
      trigger='click'
      offset={[14, 5]}
      noPadding
      hideOnClick
      portalToBody
      onShow={() => onOpenChange?.(true)}
      onHide={() => onOpenChange?.(false)}
      content={
        <div className={s.menu}>
          <button
            type='button'
            className={s.item}
            onClick={() => onSelect(SIDE_TREE_GROUP_MENU_ACTION.GROUP)}
          >
            <div className={s.iconBox}>
              <Icon.Create className={s.itemIcon} />
            </div>
            <OverflowMarqueeText
              text={t('dsb.cms.docs.side_tree.menu.new_group')}
              className={s.itemTitle}
            />
          </button>
          <button
            type='button'
            className={s.item}
            onClick={() => onSelect(SIDE_TREE_GROUP_MENU_ACTION.PAGE)}
          >
            <div className={s.iconBox}>
              <Icon.Create className={s.itemIcon} />
            </div>
            <OverflowMarqueeText
              text={t('dsb.cms.docs.side_tree.menu.new_page')}
              className={s.itemTitle}
            />
          </button>
          <button
            type='button'
            className={s.item}
            onClick={() => onSelect(SIDE_TREE_GROUP_MENU_ACTION.MIRROR)}
          >
            <div className={s.iconBox}>
              <Icon.Create className={s.itemIcon} />
            </div>
            <OverflowMarqueeText text={mirror.action} className={s.itemTitle} />
          </button>
          <button
            type='button'
            className={s.item}
            onClick={() => onSelect(SIDE_TREE_GROUP_MENU_ACTION.RENAME)}
          >
            <div className={s.iconBox}>
              <Icon.PencilSimple className={s.itemIcon} />
            </div>
            <OverflowMarqueeText
              text={t('dsb.cms.docs.side_tree.menu.rename')}
              className={s.itemTitle}
            />
          </button>
          {!coveredByAncestor && (
            <button
              type='button'
              className={s.item}
              onClick={() =>
                onSelect(
                  inCover
                    ? SIDE_TREE_GROUP_MENU_ACTION.REMOVE_FROM_COVER
                    : SIDE_TREE_GROUP_MENU_ACTION.ADD_TO_COVER,
                )
              }
            >
              <div className={s.iconBox}>
                <CoverActionIcon className={s.itemIcon} />
              </div>
              <OverflowMarqueeText text={coverActionTitle} className={s.itemTitle} />
            </button>
          )}
          <button
            type='button'
            className={s.itemDanger}
            onClick={() => onSelect(SIDE_TREE_GROUP_MENU_ACTION.DELETE)}
          >
            <div className={s.iconBox}>
              <Icon.Delete className={s.itemDangerIcon} />
            </div>
            <OverflowMarqueeText
              text={t('dsb.cms.docs.side_tree.menu.delete')}
              className={s.itemDangerTitle}
            />
          </button>
        </div>
      }
    >
      <button
        type='button'
        className={s.trigger}
        aria-label={t('dsb.cms.docs.side_tree.group_actions')}
      >
        <Icon.More className={s.moreIcon} />
      </button>
    </Tooltip>
  )
}

export default GroupMenu
