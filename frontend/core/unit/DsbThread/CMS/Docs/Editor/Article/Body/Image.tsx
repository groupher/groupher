import { useState } from 'react'

import { imageUrl, type TImageScope } from './images'
import useSalon from './salon/image'

type TProps = { assetPublicRef: string; scope?: TImageScope }

export default function Image({ assetPublicRef, scope }: TProps) {
  const s = useSalon()
  const url = imageUrl(assetPublicRef, scope)
  const [failed, setFailed] = useState<string | null>(null)
  if (!url || url === failed) return <span role='status'>图片不可用</span>
  return (
    <img
      className={s.image}
      src={url}
      alt='文档图片'
      loading='lazy'
      referrerPolicy='no-referrer'
      onError={() => setFailed(url)}
    />
  )
}
