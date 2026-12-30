import type { TRichEditorValue } from '@groupher/rich-editor'
import { PlateView, usePlateViewEditor } from '@platejs/core/react'
import type { FC } from 'react'

import { splitBody, type TImageScope } from './images'
import useSalon from './salon/preview'
import StaticBody from './StaticBody'

type TProps = {
  value: TRichEditorValue
  imageScope?: TImageScope
}

const Preview: FC<TProps> = ({ value, imageScope }) => {
  const s = useSalon()
  const parts = splitBody(value)
  const textOnly = parts?.length === 1 && parts[0].type === 'text'
  const editor = usePlateViewEditor({ value: textOnly ? value : [] }, [value])
  if (!textOnly) return <StaticBody value={value} imageScope={imageScope} />

  return <PlateView editor={editor} value={value} className={s.wrapper} />
}

export default Preview
