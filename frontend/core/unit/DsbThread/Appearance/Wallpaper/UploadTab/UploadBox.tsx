import * as Icon from '@groupher/icons/site'
import { type FC, memo, useMemo } from 'react'

import useTrans from '~/hooks/useTrans'
import MenuButton from '~/ui/Buttons/MenuButton'

import useSalon from './salon/upload_box'

const UploadBox: FC = () => {
  const s = useSalon()
  const { t } = useTrans()
  const menuOptions = useMemo(
    () => [
      {
        key: 'url',
        icon: Icon.Copy,
        title: t('dsb.appearance.wallpaper.editor.image_url'),
      },
    ],
    [t],
  )

  return (
    <div className={s.wrapper}>
      <div className={s.menu}>
        <MenuButton placement='bottom-end' options={menuOptions}>
          <Icon.More className={s.moreIcon} />
        </MenuButton>
      </div>
      <Icon.Upload className={s.uploadIcon} />
      <div className={s.title}>{t('dsb.appearance.wallpaper.editor.upload_image')}</div>
    </div>
  )
}

export default memo(UploadBox)
