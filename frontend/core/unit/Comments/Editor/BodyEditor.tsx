import { type FC, lazy, memo, Suspense } from 'react'

const RichEditor = lazy(() => import('~/unit/RichEditor'))

type TProps = {
  body?: string
  onChange?: (v: string) => void
  placeholder?: string
}

const CommentBodyEditor: FC<TProps> = ({ body, onChange, placeholder }) => {
  const parsed = body ? JSON.parse(body) : undefined
  return (
    <Suspense>
      <RichEditor
        fluid
        type='comment'
        defaultValue={Array.isArray(parsed) ? parsed : undefined}
        placeholder={placeholder}
        onChange={(value) => onChange?.(JSON.stringify(value))}
      />
    </Suspense>
  )
}

export default memo(CommentBodyEditor)
