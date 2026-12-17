import { cn } from '~/css'
import useTheme from '~/hooks/useTheme'

export default function useShowcaseFrame() {
  const { isDarkTheme } = useTheme()

  return cn(
    'keyboard-wall border-12 overflow-hidden rounded-4xl',
    isDarkTheme ? 'border-zinc-800 border-x-20' : 'border-zinc-200',
  )
}
