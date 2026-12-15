import HookSVG from '@groupher/icons/site/Check'
import type { FC } from 'react'

import SIZE from '~/const/size'
import type { TSizeTSM } from '~/spec'

import useSalon from './salon/toggle_switch'

type TProps = {
  size?: TSizeTSM
  checked?: boolean
  disabled?: boolean
  'aria-label'?: string
  onChange?: (checked: boolean) => void
}

const ToggleSwitch: FC<TProps> = ({
  size = SIZE.SMALL,
  checked = false,
  disabled = false,
  'aria-label': ariaLabel,
  onChange = console.log,
}) => {
  const s = useSalon({ size, checked, disabled })

  return (
    <button
      type='button'
      className={s.wrapper}
      aria-label={ariaLabel}
      aria-checked={checked}
      role='switch'
      disabled={disabled}
      onClick={() => onChange(!checked)}
    >
      <div className={s.track}>
        <div className={s.indicator}>
          <HookSVG className={s.checkIcon} />
        </div>
      </div>
    </button>
  )
}

export default ToggleSwitch
