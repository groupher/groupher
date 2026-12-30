import type { TRichEditorValue } from '@groupher/rich-editor'
import { lazy, Suspense } from 'react'

import Image from './Image'
import { splitBody, type TImageScope } from './images'

const RichEditorStatic = lazy(() => import('~/unit/RichEditor/Static'))

type TProps = { value: TRichEditorValue; imageScope?: TImageScope }

export default function StaticBody({ value, imageScope }: TProps) {
  const parts = splitBody(value)
  if (!parts) return <div role='alert'>当前图片格式无法显示</div>
  return (
    <Suspense fallback={null}>
      {parts.map((part) =>
        part.type === 'image' ? (
          <Image key={part.key} assetPublicRef={part.ref} scope={imageScope} />
        ) : (
          <RichEditorStatic key={part.key} value={part.value} />
        ),
      )}
    </Suspense>
  )
}
