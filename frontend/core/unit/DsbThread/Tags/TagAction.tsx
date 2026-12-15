import EditSVG from '@groupher/icons/site/Edit'
import SettingSVG from '@groupher/icons/site/Settings'
import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'

import useTags from '../logic/useTags'
import useSalon from './salon/tag_action'
import type { TProps as TTagBarProps } from './TagBar'

type TProps = TTagBarProps & {
  onEdit: () => void
}

const TagAction: FC<TProps> = ({ tag, onSetting, onEdit }) => {
  const s = useSalon()
  const { t } = useTrans()

  const { editingTag, editTag } = useTags()
  const isEditMode = editingTag?.id === tag.id
  const openSetting = (): void => {
    editTag('settingTag', tag)
    onSetting(tag)
  }

  if (isEditMode) return null

  return (
    <div className={s.wrapper}>
      <button
        type='button'
        className={s.editIconBox}
        onClick={onEdit}
        aria-label={t('dsb.aria.edit_tag')}
      >
        <EditSVG className={s.icon} />
      </button>
      <button
        type='button'
        className={s.iconBox}
        onClick={openSetting}
        aria-label={t('dsb.aria.tag_settings')}
      >
        <SettingSVG className={s.icon} />
      </button>
    </div>
  )
}

export default TagAction
