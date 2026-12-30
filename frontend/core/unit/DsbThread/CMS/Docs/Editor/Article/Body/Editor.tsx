import type { TRichEditorHandle, TRichEditorValue } from '@groupher/rich-editor'
import { forwardRef, useRef } from 'react'

import RichEditor from '~/unit/RichEditor'

import Image from './Image'
import { replaceText, splitBody, type TImageScope } from './images'

type TProps = {
  value: TRichEditorValue
  editorKey?: string
  imageScope?: TImageScope
  onChange: (value: TRichEditorValue) => void
}

const Editor = forwardRef<TRichEditorHandle, TProps>(function Editor(
  { value, editorKey = '', imageScope, onChange },
  ref,
) {
  const parts = splitBody(value)
  const latest = useRef(parts)
  latest.current = parts
  if (!parts) return <div role='alert'>当前图片格式无法安全编辑</div>
  if (parts.length === 1 && parts[0].type === 'text') {
    return <RichEditor key={editorKey} ref={ref} fluid defaultValue={value} onChange={onChange} />
  }

  const lastText = parts.findLastIndex((part) => part.type === 'text')
  const update = (index: number, blocks: TRichEditorValue) => {
    if (!latest.current || !blocks.length) return
    const next = replaceText(latest.current, index, blocks)
    latest.current = splitBody(next)
    if (latest.current) onChange(next)
  }
  return parts.map((part, index) =>
    part.type === 'image' ? (
      <Image key={part.key} assetPublicRef={part.ref} scope={imageScope} />
    ) : (
      <RichEditor
        key={editorKey + ':' + part.key}
        ref={lastText === index ? ref : undefined}
        fluid
        defaultValue={part.value}
        onChange={(blocks) => update(index, blocks)}
      />
    ),
  )
})

export default Editor
