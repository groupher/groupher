import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TSubmitState } from '~/spec'
import SubmitButton from '~/ui/Buttons/SubmitButton'
import WordsCounter from '~/ui/WordsCounter'
import { isWordsCountValid } from '~/ui/WordsCounter/helper'

import useSalon from './salon/footer'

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
    isReady: !disabled && (keepPublishedBody || isWordsCountValid(body, 10, 1000)),
  }

  return (
    <div className={s.wrapper}>
      {!keepPublishedBody && <WordsCounter body={body} bottom={3} min={10} max={1000} />}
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
