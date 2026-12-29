import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TSubmitState } from '~/spec'
import SubmitButton from '~/ui/Buttons/SubmitButton'

import useSalon from './salon/footer'
import { isCommentBodyValid } from './validateBody'

type TProps = {
  keepPublishedBody?: boolean
  disabled?: boolean
  body: string
  label?: string
  submitState: TSubmitState
  onPublish: () => void
  onCancel: () => void
}

const EditorFooter: FC<TProps> = ({
  body,
  label,
  submitState,
  onPublish,
  onCancel,
  disabled,
  keepPublishedBody,
}) => {
  const s = useSalon()
  const { t } = useTrans()
  const resolvedLabel = label ?? t('comment.submit.publish')
  const resolvedSubmitState = {
    ...submitState,
    isReady: !disabled && (keepPublishedBody || isCommentBodyValid(body)),
  }

  return (
    <div className={s.wrapper}>
      <SubmitButton
        okText={resolvedLabel}
        submitState={resolvedSubmitState}
        onPublish={onPublish}
        onCancel={onCancel}
      />
    </div>
  )
}

export default EditorFooter
