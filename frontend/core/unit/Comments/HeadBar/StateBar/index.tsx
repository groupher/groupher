import EditPenSVG from '@groupher/icons/site/Edit'
import { type FC, memo } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import LavaLampLoading from '~/ui/Loading/LavaLampLoading'

import type { TProps as TBase } from '..'
import useSalon from '../salon/state_bar'
import SortMenu from './SortMenu'

type TProps = Pick<TBase, 'mode' | 'apiMode' | 'isAllFolded' | 'loading' | 'basicState'> & {
  callEditor?: () => void
}

const StateBar: FC<TProps> = ({
  basicState,
  mode,
  isAllFolded,
  loading,
  apiMode,
  callEditor = console.log,
}) => {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <div className={s.totalCount}>
        <div className={s.totalTitle}>
          {t('comment.state.title')}
          <div className={s.totalNum}>{basicState.totalCount}</div>
        </div>
      </div>
      <div className={s.actions}>
        {loading && <LavaLampLoading right={15} />}

        <SortMenu mode={mode} isAllFolded={isAllFolded} apiMode={apiMode} />
        <Button size='small' space={2.5} onClick={() => callEditor()}>
          <EditPenSVG className={s.editIcon} />
          {t('comment.state.write')}
        </Button>
      </div>
    </div>
  )
}

export default memo(StateBar)
