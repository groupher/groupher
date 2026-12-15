import FolderPlusSVG from '@groupher/icons/site/FolderPlus'
import InfoSVG from '@groupher/icons/site/Info'
import DatabaseArrowUpSVG from '@groupher/icons/site/Upload'
import type { FC, SVGProps } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TTransKey } from '~/spec'

import useSalon from './salon/workspace_actions'

type TActionKey = 'status' | 'addGroup' | 'importContent'

type TAction = {
  key: TActionKey
  labelKey: TTransKey
  Icon: FC<SVGProps<SVGSVGElement>>
}

type TProps = {
  onAddGroup: () => void
}

const ACTIONS: TAction[] = [
  {
    key: 'addGroup',
    labelKey: 'dsb.doc.empty_action.add_group',
    Icon: FolderPlusSVG,
  },
  {
    key: 'importContent',
    labelKey: 'dsb.doc.empty_action.import_content',
    Icon: DatabaseArrowUpSVG,
  },
  {
    key: 'status',
    labelKey: 'dsb.doc.empty_action.status',
    Icon: InfoSVG,
  },
]

const WorkspaceActions: FC<TProps> = ({ onAddGroup }) => {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <div className={s.grid}>
        {ACTIONS.map(({ key, labelKey, Icon }) => {
          const label = t(labelKey)

          return (
            <button
              key={key}
              type='button'
              className={s.card}
              aria-label={label}
              onClick={key === 'addGroup' ? onAddGroup : undefined}
            >
              <Icon className={s.icon} />
              <span className={s.title}>{label}</span>
            </button>
          )
        })}
      </div>
    </div>
  )
}

export default WorkspaceActions
