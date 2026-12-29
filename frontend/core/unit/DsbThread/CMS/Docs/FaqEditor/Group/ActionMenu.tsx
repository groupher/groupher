import * as Icon from '@groupher/icons/site'

import Tooltip from '~/ui/Tooltip'

import useSalon from '../salon/group/action_menu'
import type { TMenuItem } from './menuItems'

type TProps<TAction extends string> = {
  items: readonly TMenuItem<TAction>[]
  ariaLabel: string
  onOpenChange?: (open: boolean) => void
  onSelect: (action: TAction) => void
}

const ICONS = {
  add: Icon.Plus,
  rename: Icon.Edit,
  duplicate: Icon.Copy,
  delete: Icon.Delete,
}

export default function ActionMenu<TAction extends string>({
  items,
  ariaLabel,
  onOpenChange,
  onSelect,
}: TProps<TAction>) {
  const s = useSalon()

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
          {items.map((item) => {
            const Icon = ICONS[item.icon]

            return (
              <button
                key={item.action}
                type='button'
                className={s.item}
                onClick={() => onSelect(item.action)}
              >
                <div className={s.iconBox}>
                  <Icon className={s.icon} />
                </div>
                <span className={s.title}>{item.title}</span>
              </button>
            )
          })}
        </div>
      }
    >
      <button type='button' className={s.trigger} aria-label={ariaLabel}>
        <Icon.More className={s.triggerIcon} />
      </button>
    </Tooltip>
  )
}
