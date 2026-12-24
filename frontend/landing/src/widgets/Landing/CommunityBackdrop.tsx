import useSalon from './salon/community_hero_scene'

export default function CommunityBackdrop({ scene }: { scene: string }) {
  const s = useSalon()
  return <img className={s.backdrop} src={`/landing/hero-backdrops/${scene}.svg`} alt='' />
}
