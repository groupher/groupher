import { useEffect, useRef, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import type { FeedbackScreen } from '~/query/ticketFeedback'

import Directory from './Directory'
import useSalon from './salon'

type Props = {
  community: string
  ticketNumber?: number
  title: string
  onClose: () => void
}

export default function Panel({ community, ticketNumber, title, onClose }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const [stack, setStack] = useState<{ screen: FeedbackScreen; label?: string }[]>([
    { screen: { type: 'sources' } },
  ])
  const { screen, label } = stack[stack.length - 1]
  const panel = useRef<HTMLElement>(null)
  const close = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    const previous = document.activeElement
    close.current?.focus()
    return () => {
      if (previous instanceof HTMLElement && previous.isConnected) previous.focus()
    }
  }, [])
  useEffect(() => {
    if (!panel.current?.contains(document.activeElement)) close.current?.focus()
  }, [screen])

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const dialog = panel.current
      if (!dialog || event.defaultPrevented) return
      const owner = event.target instanceof Element && event.target.closest('[aria-modal="true"]')
      if (owner && owner !== dialog) return
      if (event.key === 'Escape') {
        event.preventDefault()
        event.stopPropagation()
        onClose()
      }
      if (event.key !== 'Tab') return
      const controls = dialog.querySelectorAll<HTMLElement>(
        'button:enabled, a[href], select:enabled',
      )
      const first = controls[0]
      const last = controls[controls.length - 1]
      const focused = document.activeElement
      if (!dialog.contains(focused) || focused === (event.shiftKey ? first : last)) {
        event.preventDefault()
        const target = event.shiftKey ? last : first
        target?.focus()
      }
    }
    document.addEventListener('keydown', onKeyDown, true)
    return () => document.removeEventListener('keydown', onKeyDown, true)
  }, [onClose])

  return (
    <section ref={panel} role='dialog' aria-modal='true' aria-label={title} className={s.panel}>
      <div className={s.header}>
        <h2 className={s.title}>{title}</h2>
        <button type='button' ref={close} className={s.button} onClick={onClose}>
          {t('ticket.feedback.close')}
        </button>
      </div>
      <nav className={s.nav}>
        {stack.length > 1 && (
          <button type='button' className={s.button} onClick={() => setStack(stack.slice(0, -1))}>
            {t('ticket.feedback.back')}
          </button>
        )}
        <button
          type='button'
          aria-pressed={stack.length === 1 && screen.type === 'sources'}
          onClick={() => setStack([{ screen: { type: 'sources' } }])}
        >
          {t('ticket.feedback.sources')}
        </button>
      </nav>
      <Directory
        label={label}
        key={JSON.stringify(screen)}
        community={community}
        ticketNumber={ticketNumber}
        screen={screen}
        open={(next, label) => setStack([...stack, { screen: next, label }])}
        filter={(reason) => {
          if (screen.type === 'participants')
            setStack([...stack.slice(0, -1), { screen: { ...screen, reason }, label }])
        }}
      />
    </section>
  )
}
