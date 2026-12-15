import ArrowSVG from '@groupher/icons/site/CaretLeft'
import EditSVG from '@groupher/icons/site/Edit'
import MoreSVG from '@groupher/icons/site/More'
import type { FC } from 'react'

import { cn } from '~/css'
import Tooltip from '~/ui/Tooltip'

import DeleteMenu from './DeleteMenu'
import GroupInputer from './GroupInputer'
import useSalon from './salon/group_head'
import type { TGroupHeadProps } from './spec'

const GroupHead: FC<TGroupHeadProps> = ({
  title,
  currentIndex,
  collapsed = false,
  editingGroup,
  editingGroupIndex,
  dragHandle = null,
  onToggle,
  onEdit,
  onDelete,
  onCancelEdit,
  onChangeEdit,
  onConfirmEdit,
}) => {
  const s = useSalon()
  const dragHandleNode = dragHandle ? <div className={s.dragSlot}>{dragHandle}</div> : null

  if (editingGroup !== null && editingGroupIndex === currentIndex) {
    return (
      <div className={s.wrapper}>
        <GroupInputer
          value={editingGroup}
          onChange={onChangeEdit}
          onConfirm={onConfirmEdit}
          onCancel={onCancelEdit}
        />
      </div>
    )
  }

  const titleNode = onToggle ? (
    <button type='button' className={s.titleButton} onClick={onToggle}>
      {title}
      <ArrowSVG className={cn(s.arrowIcon, collapsed && s.arrowCollapsed)} />
    </button>
  ) : (
    <div className={s.title}>{title}</div>
  )

  return (
    <div className={s.wrapper}>
      {dragHandleNode}
      {titleNode}
      <div className='grow' />
      {onEdit && <EditSVG className={s.editIcon} onClick={() => onEdit(title, currentIndex)} />}
      {onDelete && (
        <Tooltip
          content={<DeleteMenu onDelete={onDelete} />}
          placement='bottom-end'
          trigger='click'
          offset={[4, 0]}
          hideOnClick
          noPadding
        >
          <MoreSVG className={s.settingIcon} />
        </Tooltip>
      )}
    </div>
  )
}

export default GroupHead
