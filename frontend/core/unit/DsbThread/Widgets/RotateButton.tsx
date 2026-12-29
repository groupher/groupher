import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'

import useSalon from './salon'

export default function RotateButton({
  disabled,
  onRotate,
}: {
  disabled: boolean
  onRotate: () => void
}) {
  const [confirming, setConfirming] = useState(false)
  const { t } = useTrans()
  const s = useSalon()

  if (!confirming) {
    return (
      <Button ghost size='small' disabled={disabled} onClick={() => setConfirming(true)}>
        {t('dsb.widget.install.rotate')}
      </Button>
    )
  }

  return (
    <div className={s.form}>
      <p role='alert'>{t('dsb.widget.install.confirm_rotate')}</p>
      <div className={s.actions}>
        <Button
          red
          size='small'
          disabled={disabled}
          onClick={() => {
            setConfirming(false)
            onRotate()
          }}
        >
          {t('dsb.widget.install.replace')}
        </Button>
        <Button ghost size='small' disabled={disabled} onClick={() => setConfirming(false)}>
          {t('dsb.cms.action.cancel')}
        </Button>
      </div>
    </div>
  )
}
