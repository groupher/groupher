import useTwBelt from '~/hooks/useTwBelt'

const PREVIEW = 'relative m-0 grid min-h-48 place-items-center rounded-2xl border sm:min-h-60'

export default function useSalon() {
  const { cn, br, fg } = useTwBelt()

  return {
    wrapper: 'mx-auto w-full max-w-6xl px-6 pb-8 pt-16 sm:px-10 sm:pt-24 lg:px-16',
    header: 'pb-12 sm:pb-16',
    title: cn('text-5xl leading-none font-semibold tracking-tighter sm:text-7xl', fg('title')),
    intro: cn('mt-5 text-base sm:text-lg', fg('digest')),
    section: cn('border-t py-8 sm:py-10', br('divider')),
    sectionHeader: 'mb-5 flex items-start justify-between gap-4 sm:mb-6 sm:items-center',
    sectionTitle: cn('text-2xl font-semibold tracking-tight', fg('title')),
    description: cn('mt-1 text-sm leading-relaxed', fg('digest')),
    download: cn(
      'inline-flex min-h-11 shrink-0 items-center gap-2 rounded-full border px-4 text-sm font-medium',
      'hover:underline focus-visible:outline-2 focus-visible:outline-offset-4',
      br('divider'),
      fg('title'),
    ),
    downloadIcon: 'size-4',
    previews: 'grid grid-cols-1 gap-3 sm:grid-cols-2 sm:gap-4',
    light: cn(PREVIEW, 'border-stone-200 bg-stone-100 text-stone-700'),
    dark: cn(PREVIEW, 'border-neutral-800 bg-neutral-900 text-neutral-300'),
    logo: 'my-12 size-24 object-contain sm:size-28',
    caption: 'absolute bottom-4 left-5 text-xs font-medium',
  }
}
