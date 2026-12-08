import useTheme from '~/hooks/useTheme'
import useTopGlow from '~/hooks/useTopGlow'
import useTwBelt from '~/hooks/useTwBelt'
import { toCssOpacity } from '~/lib/opacity'
import { buildTopGlowBackground, resolveTopGlow } from '~/lib/topGlow'

export default function useSalon() {
  const { cn } = useTwBelt()

  const { theme } = useTheme()

  const { glowType, glowFixed, glowOpacity } = useTopGlow()
  const glow = resolveTopGlow(glowType, theme)

  const glowPosition = glowFixed ? 'fixed' : 'absolute'
  const isAbsolute = glowPosition === 'absolute'

  return {
    bgStyle: buildTopGlowBackground(glow),
    wrapper: cn(
      'pointer-events-none z-1 w-full',
      isAbsolute ? 'absolute top-0 right-0 h-2/5' : 'fixed inset-0 h-screen',
      glowPosition,
    ),
    opacity: toCssOpacity(glowOpacity),
  }
}
