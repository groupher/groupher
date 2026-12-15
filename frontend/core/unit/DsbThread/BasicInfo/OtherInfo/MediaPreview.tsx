import ArrowSVG from '@groupher/icons/site/ArrowUpRight'
import type { FC } from 'react'

import Img from '~/Img'
import type { TMediaReport } from '~/spec'

import useSalon from '../salon/other_info/media_preview'

type TProps = {
  item: TMediaReport
}

const MediaPreview: FC<TProps> = ({ item }) => {
  const s = useSalon()
  const { url, favicon, siteName, title } = item

  return (
    <div className={s.wrapper}>
      <div className={s.brand}>
        <Img className={s.favicon} src={favicon} />
        <div className={s.siteName}>{siteName}</div>
      </div>

      <a className={s.title} href={url} target='_blank' rel='noreferrer'>
        {title}
      </a>
      <div className={s.arrowBox}>
        <ArrowSVG className={s.arrow} />
      </div>
    </div>
  )
}

export default MediaPreview
