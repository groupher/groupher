import * as Icon from '@groupher/icons/site'
import { type FC } from 'react'

import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/copy_button'

type TProps = {
  done: boolean
  failed: boolean
}

const CopyButton: FC<TProps> = ({ done, failed }) => {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div>
      {!done && !failed && <Icon.Copy className={s.copyIcon} />}
      {(done || failed) && (
        <div className={s.copyedHint}>
          <div className={s.copyedText} role='status'>
            {t(failed ? 'ui.copyFailed' : 'ui.copied')}
          </div>
        </div>
      )}
    </div>
  )
}

export default CopyButton
