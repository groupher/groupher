import JoinEyeSVG from '@groupher/icons/artwork/JoinEye'
import EditPenSVG from '@groupher/icons/site/Edit'
import type { FC, SVGProps } from 'react'

import type { TTransKey } from '~/spec'

import { DOC_EDITOR_MODE } from '../../Editor/constant'
import type { TDocEditorMode } from '../../Editor/spec'

type TModeItem = {
  key: TDocEditorMode
  label: TTransKey
  Icon: FC<SVGProps<SVGSVGElement>>
}

export const MODE_ITEMS: readonly TModeItem[] = [
  { key: DOC_EDITOR_MODE.EDIT, label: 'dsb.doc.action.edit', Icon: EditPenSVG },
  {
    key: DOC_EDITOR_MODE.PREVIEW,
    label: 'dsb.doc.action.preview',
    Icon: JoinEyeSVG,
  },
]
