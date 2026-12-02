import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, landingTitle } = useTwBelt()
  return {
    wrapper: 'w-full my-20',
    slogan: 'text-center px-6 mb-12',
    title: landingTitle(),
    desc: cn('text-lg mt-3 text-balance', fg('digest')),
    body: 'relative isolate',
    columns: 'dashboard-intro-columns mx-auto max-w-5xl',
    chapters: 'min-w-0',
  }
}
