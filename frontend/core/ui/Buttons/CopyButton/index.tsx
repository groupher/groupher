import { type FC, useEffect, useState } from 'react'

import useClipboard from '~/hooks/useClipboard'
import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/copy_button'
import AnimatedCopyButton from './Animate'

type TProps = {
  value: string
  label?: string
}

const CopyButton: FC<TProps> = ({ value, label }) => {
  const s = useSalon()
  const { t } = useTrans()
  const [clipboard, copy] = useClipboard()
  const [dismissed, setDismissed] = useState<typeof clipboard | null>(null)
  const done = clipboard.value === value && !clipboard.error && clipboard !== dismissed

  useEffect(() => {
    if (!done) return
    const timer = setTimeout(() => setDismissed(clipboard), 3000)
    return () => clearTimeout(timer)
  }, [clipboard, done])

  const handleCopy = () => {
    void copy(value)
  }

  return (
    <div className={s.wrapper}>
      <button
        type='button'
        onClick={handleCopy}
        className='cursor-default'
        aria-label={done ? t('ui.copied') : (label ?? t('ui.copy'))}
      >
        <AnimatedCopyButton done={done} failed={Boolean(clipboard.error)} />
      </button>
    </div>
  )
}

export default CopyButton
