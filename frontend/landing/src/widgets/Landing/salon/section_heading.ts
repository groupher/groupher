import useTheme from '~/hooks/useTheme'
import useTwBelt from '~/hooks/useTwBelt'

export default function useSectionHeading() {
  const { isDarkTheme } = useTheme()
  const { cn, fg, landingTitle } = useTwBelt()

  return {
    slogan: 'column align-both mb-10 text-center',
    title: landingTitle(),
    desc: cn('text-lg mt-3', fg('digest'), isDarkTheme && 'opacity-65'),
  }
}
