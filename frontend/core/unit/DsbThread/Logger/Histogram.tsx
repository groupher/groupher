import { useEffect, useRef } from 'react'

import useTrans from '~/hooks/useTrans'

type TBucket = { day: string; info: number; warning: number; error: number }
type TProps = {
  buckets: TBucket[]
  selection?: { after: string; before: string }
  onSelect: (range: { after: string; before: string }) => void
}
export default function Histogram({ buckets, onSelect, selection }: TProps) {
  const { t } = useTrans()
  const start = useRef<string | null>(null)
  useEffect(() => {
    const clear = () => {
      start.current = null
    }
    window.addEventListener('pointerup', clear)
    window.addEventListener('pointercancel', clear)
    window.addEventListener('blur', clear)
    return () => {
      window.removeEventListener('pointerup', clear)
      window.removeEventListener('pointercancel', clear)
      window.removeEventListener('blur', clear)
    }
  }, [])
  const max = Math.max(1, ...buckets.map((b) => b.info + b.warning + b.error))
  const select = (day: string) => {
    const dates = [start.current ?? day, day].sort()
    const before = new Date(dates[1])
    before.setUTCDate(before.getUTCDate() + 1)
    onSelect({ after: new Date(dates[0]).toISOString(), before: before.toISOString() })
    start.current = null
  }
  return (
    <div>
      <p className='mb-3 text-sm'>
        UTC · {t('logger.info')} / {t('logger.warning')} / {t('logger.error')}
      </p>
      <div className='flex h-40 items-end gap-1' role='group' aria-label={t('logger.histogram')}>
        {buckets.map((b) => (
          <button
            type='button'
            key={b.day}
            className='flex h-full min-w-0 flex-1 flex-col justify-end rounded-sm focus-visible:outline-2'
            aria-pressed={
              !!selection &&
              new Date(b.day).getTime() >= new Date(selection.after).getTime() &&
              new Date(b.day).getTime() < new Date(selection.before).getTime()
            }
            style={{
              opacity:
                !selection ||
                (new Date(b.day).getTime() >= new Date(selection.after).getTime() &&
                  new Date(b.day).getTime() < new Date(selection.before).getTime())
                  ? 1
                  : 0.3,
            }}
            title={`${b.day} UTC · ${t('logger.info')} ${b.info} · ${t('logger.warning')} ${b.warning} · ${t('logger.error')} ${b.error}`}
            aria-label={`${t('logger.select')} ${b.day} UTC`}
            onPointerDown={(event) => {
              if (event.button === 0) start.current = b.day
            }}
            onPointerUp={(event) => {
              if (event.button === 0) select(b.day)
            }}
            onClick={(event) => {
              if (event.detail === 0) {
                start.current = null
                select(b.day)
              }
            }}
            onKeyDown={(e) => {
              if (e.key === 'Enter' || e.key === ' ') {
                e.preventDefault()
                start.current = null
                select(b.day)
              }
            }}
          >
            <span className='w-full bg-red-500' style={{ height: `${(b.error / max) * 100}%` }} />
            <span
              className='w-full bg-amber-400'
              style={{ height: `${(b.warning / max) * 100}%` }}
            />
            <span
              className='w-full rounded-t bg-neutral-400'
              style={{ height: `${(b.info / max) * 100}%` }}
            />
          </button>
        ))}
      </div>
    </div>
  )
}
