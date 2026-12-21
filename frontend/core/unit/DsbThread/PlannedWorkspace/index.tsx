import useTrans from '~/hooks/useTrans'
import type { TTransKey } from '~/spec'

import Portal from '../Portal'
import useSalon from './salon'

export default function PlannedWorkspace({ title }: { title: TTransKey }) {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <Portal title={t(title)} />
      <div className={s.holder}>{t('dsb.workspace.planned')}</div>
    </div>
  )
}
