/*
 */

import DownloadSVG from '@groupher/icons/site/Download'
import type { FC } from 'react'

import Tooltip from '~/ui/Tooltip'

import Panel from './Panel'
import useSalon from './salon'

const GetMe: FC = () => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <Tooltip content={<Panel />} placement='bottom-end' noPadding>
        <DownloadSVG className={s.downloadIcon} />
      </Tooltip>
    </div>
  )
}

export default GetMe
