import { COLOR } from '~/const/colors'
import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, bg, fg, br, fill, rainbow, hover } = useTwBelt()
  const title = fg('title')
  const muted = cn('text-sm leading-relaxed', fg('digest'))
  const panel = cn('min-w-0 rounded-lg border', br('divider'), bg('card'))
  const badge = 'rounded-md px-2 py-1 text-xs'
  return {
    active: cn(badge, rainbow(COLOR.GREEN, 'fg'), rainbow(COLOR.GREEN, 'bgLite')),
    closeButton: cn('align-both size-10 rounded-lg button-reset', hover('box')),
    closeIcon: cn('size-3.5', fg('digest')),
    brand: 'align-both size-9 shrink-0 rounded-lg bg-white',
    brandIcon: 'size-7 text-black',
    top: 'flex min-w-0 items-start justify-between gap-2',
    communities: 'flex min-w-0 max-w-1/2 flex-wrap justify-end gap-2',
    section: 'space-y-4',
    heading: cn('text-base font-medium', title),
    title: cn('text-lg font-semibold', title),
    muted,
    group: 'space-y-3',
    header: 'flex flex-wrap items-center justify-between gap-3',
    row: 'flex min-w-0 flex-wrap items-center gap-2',
    endpoint: cn(panel, 'flex items-center justify-between gap-3 px-4 py-3'),
    url: cn('min-w-0 break-all text-sm', title),
    guide: 'space-y-3 p-2 text-left text-sm leading-5',
    guideTitle: cn('text-base font-semibold leading-6', title),
    steps: 'space-y-3',
    step: 'flex items-start gap-2.5',
    number: cn(
      'align-both size-5 shrink-0 rounded-full border text-xs font-medium',
      br('divider'),
      title,
    ),
    stepTitle: cn('font-medium', title),
    stepDetail: cn('mt-0.5', fg('digest')),
    info: cn('align-both size-5 cursor-help rounded-full', bg('hoverBg')),
    infoIcon: cn('size-4', fill('digest')),
    summary: cn('w-fit cursor-pointer text-sm font-medium', title),
    card: cn(panel, 'flex items-start gap-3 p-4'),
    client: cn('align-both size-9 shrink-0 rounded-lg', bg('hoverBg')),
    icon: cn('size-5', fill('digest')),
    body: 'min-w-0 grow space-y-2',
    name: cn('break-all text-base font-medium', title),
    badge: cn(badge, bg('hoverBg'), fg('digest')),
    logo: 'size-5 shrink-0 rounded-md object-cover overflow-hidden',
    community: cn('flex min-w-0 max-w-full items-center gap-1.5 text-sm', title),
    separator: cn('border-t pt-5', br('divider')),
    drawer: 'mx-auto w-full max-w-2xl space-y-6 px-5 py-6 sm:p-8',
    metadata: cn(muted, 'grid grid-cols-1 gap-4 sm:grid-cols-2'),
    value: cn('break-words', title),
    grant: cn(panel, 'space-y-3 p-4'),
    controls: 'flex flex-wrap items-center gap-3',
    modal: 'space-y-4 p-5',
  }
}
