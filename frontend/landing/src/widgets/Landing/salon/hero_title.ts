import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg } = useTwBelt()

  return {
    title: cn('landing-hero-title mb-5', fg('digest')),
    emphasis: fg('title'),
  }
}
