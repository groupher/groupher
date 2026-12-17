import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import TYPE from '~/const/type'
import useTrans from '~/hooks/useTrans'
import Drawer from '~/ui/Drawer'

import { DOC_INFO_LABEL_KEY } from '../constant'
import DocInfoPanel from '../DocInfo/Panel'
import useSalon from '../salon/doc_info/drawer'

type TProps = {
  show: boolean
  onClose: () => void
}

const DocInfoDrawer: FC<TProps> = ({ show, onClose }) => {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <Drawer show={show} onClose={onClose} type={TYPE.DRAWER.DOC_INFO}>
      <div className={s.wrapper}>
        <div className={s.header}>
          <div className={s.titleGroup}>
            <Icon.Info className={s.titleIcon} />
            <div className={s.title}>{t(DOC_INFO_LABEL_KEY.TITLE)}</div>
          </div>
          <button
            type='button'
            className={s.closeButton}
            aria-label={t(DOC_INFO_LABEL_KEY.CLOSE)}
            onClick={onClose}
          >
            <Icon.Close className={s.closeIcon} />
          </button>
        </div>

        <div className={s.body}>
          <DocInfoPanel />
        </div>
      </div>
    </Drawer>
  )
}

export default DocInfoDrawer
