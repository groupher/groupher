import { useState } from 'react'

import useTrans from '~/hooks/useTrans'

import { isCompleteLogId, isValidLogJobId, isValidLogText } from './filters'
import useSalon from './salon'

type TProps = {
  id?: string
  value: string
  onCommit: (value: string) => void
  uuid?: boolean
  jobId?: boolean
  disabled?: boolean
}

/** 未提交文本留在输入框，完整筛选在失焦或 Enter 后提交。 */
export default function FilterInput({
  id,
  value,
  onCommit,
  uuid = false,
  jobId = false,
  disabled,
}: TProps) {
  const s = useSalon()
  const { t } = useTrans()
  const [state, setState] = useState({ value, draft: value })
  if (state.value !== value) setState({ value, draft: value })
  const draft = state.value === value ? state.draft : value
  const overlong = !isValidLogText(draft.trim())
  const invalid =
    overlong ||
    (uuid && !isCompleteLogId(draft.trim())) ||
    (jobId && !isValidLogJobId(draft.trim()))
  return (
    <input
      id={id}
      className={s.input}
      disabled={disabled}
      value={draft}
      aria-invalid={invalid}
      title={
        invalid
          ? t(overlong ? 'logger.invalidText' : jobId ? 'logger.invalidJobId' : 'logger.invalidId')
          : undefined
      }
      onChange={(event) => setState({ value, draft: event.target.value })}
      onBlur={() => {
        const next = draft.trim()
        if (!invalid && next !== value) onCommit(next)
      }}
      onKeyDown={(event) => {
        if (event.key === 'Enter' && !event.nativeEvent.isComposing) {
          event.preventDefault()
          event.currentTarget.blur()
        }
      }}
    />
  )
}
