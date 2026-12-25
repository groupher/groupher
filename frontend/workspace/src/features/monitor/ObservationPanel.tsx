import { type ReactNode, useCallback, useEffect, useRef } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import CopyButton from '~/ui/Buttons/CopyButton'
import Drawer from '~/ui/Drawer'

import useSalon from './salon/panel'

/** 所有来源只组合一层 Drawer；面板内的返回由来源导航状态控制。 */
export default function ObservationPanel({
  title,
  onClose,
  onBack,
  children,
  initialScroll,
  focusRecord,
  navigationKey,
  openerId,
}: {
  title: string
  onClose: () => void
  onBack?: () => void
  initialScroll?: number
  focusRecord?: string
  navigationKey?: string
  openerId?: string
  children: ReactNode
}) {
  const s = useSalon()
  const { t } = useTrans()
  const panel = useRef<HTMLDivElement>(null)
  const close = useRef(onClose)
  close.current = onClose

  const opener = useRef(
    typeof document !== 'undefined' && document.activeElement instanceof HTMLElement
      ? document.activeElement
      : null,
  )
  const openerIdentity = useRef(openerId)
  useEffect(
    () => () => {
      window.requestAnimationFrame(() => {
        const original = opener.current
        const row = Array.from(
          document.querySelectorAll<HTMLElement>('[data-monitor-focus-id]'),
        ).find((node) => node.dataset.monitorFocusId === openerIdentity.current)
        const target =
          row?.querySelector('button') ??
          (original?.isConnected
            ? original
            : document.querySelector<HTMLButtonElement>('[data-monitor-source-controls] button'))
        target?.focus()
      })
    },
    [],
  )

  const navigation = useRef({ initialScroll, focusRecord })
  navigation.current = { initialScroll, focusRecord }
  const attachPanel = useCallback((node: HTMLDivElement | null) => {
    panel.current = node
    if (!node) return
    const { initialScroll, focusRecord } = navigation.current
    node.focus()
    const scroll = node.closest('[data-drawer-scroll-container]')
    if (scroll && initialScroll != null) scroll.scrollTop = initialScroll
    if (focusRecord)
      Array.from(node.querySelectorAll<HTMLElement>('[data-monitor-record-id]'))
        .find((item) => item.dataset.monitorRecordId === focusRecord)
        ?.querySelector('button')
        ?.focus()
  }, [])
  useEffect(() => {
    attachPanel(panel.current)
  }, [attachPanel, navigationKey])

  return (
    <Drawer show modal onClose={onClose}>
      <div
        className={s.wrapper}
        ref={attachPanel}
        role='dialog'
        aria-modal='true'
        aria-label={title}
        tabIndex={-1}
        onKeyDown={(event) => {
          if (event.key === 'Escape') {
            event.stopPropagation()
            close.current()
          }
          if (event.key !== 'Tab') return
          const controls = Array.from(
            panel.current?.querySelectorAll<HTMLElement>(
              'button:not(:disabled), a[href], input:not(:disabled), select:not(:disabled), [tabindex="0"]',
            ) ?? [],
          )
          const first = controls[0]
          const last = controls.at(-1)
          if (!first) {
            event.preventDefault()
            return
          }
          if (
            event.shiftKey &&
            (document.activeElement === first || document.activeElement === panel.current)
          ) {
            event.preventDefault()
            last?.focus()
          } else if (!event.shiftKey && document.activeElement === last) {
            event.preventDefault()
            first.focus()
          }
        }}
      >
        <header className={s.header}>
          {onBack && (
            <Button ghost noBorder size='small' onClick={onBack}>
              {t('monitor.back')}
            </Button>
          )}
          <h2 className={s.title}>{title}</h2>
          <div className={s.actions}>
            <CopyButton
              value={typeof window === 'undefined' ? '' : window.location.href}
              label={t('monitor.copyLink')}
            />
            <Button ghost noBorder size='small' ariaLabel={t('monitor.close')} onClick={onClose}>
              ×
            </Button>
          </div>
        </header>
        <div className={s.content}>{children}</div>
      </div>
    </Drawer>
  )
}
