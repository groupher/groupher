import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn } = useTwBelt()

  return {
    wrapper: cn('landing-preview column-center relative w-full z-20'),
    gallery: 'cover-scene-gallery relative',
  }
}
