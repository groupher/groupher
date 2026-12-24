import { mockUsers } from '~/mock'

import { useCoverScene } from '../../stores/coverScene/context'
import CommunityBackdrop from './CommunityBackdrop'
import WallpaperPicker from './CoversPreview/WallpaperPicker'
import useSalon from './salon/community_hero_scene'

const STICKERS = {
  feedback: ['speech-bubble', 'heart-burst', 'checkmark', 'sparkle-four'],
  hardware: ['crt-monitor', 'mechanical-keyboard', 'lightning-bolt', 'checkmark'],
  travel: ['earth', 'map-pin', 'paper-plane', 'sun-burst'],
  gaming: ['trophy', 'game-mint-gem', 'game-xp-badge', 'solid-star'],
  inspiration: ['sun-burst', 'butterfly', 'sparkle-four', 'heart-burst'],
  learning: ['book-stack', 'yellow-pencil', 'open-book', 'checkmark'],
  creative: ['blue-crayon', 'craft-scissors', 'instant-camera', 'sparkle-four'],
  software: ['crt-monitor', 'rocket', 'mechanical-keyboard', 'checkmark'],
  growth: ['potted-cactus', 'flower-yellow', 'solid-star', 'heart-burst'],
} as const

const AVATARS = mockUsers(12)

export default function CommunityHeroScene() {
  const s = useSalon()
  const { scene } = useCoverScene()
  const key = scene.id as keyof typeof STICKERS
  const stickers = STICKERS[key]
  const offset = Object.keys(STICKERS).indexOf(scene.id)
  const members = Array.from(
    { length: 4 },
    (_, i) => AVATARS[(Math.max(offset, 0) + i * 2) % AVATARS.length],
  )

  return (
    <div className={s.wrapper}>
      <div className={s.art} aria-hidden='true' key={scene.id}>
        <CommunityBackdrop scene={scene.id} />
        {members.map((member, index) => (
          <img
            key={member.id}
            src={member.avatar ?? ''}
            alt=''
            className={s.avatar}
            data-position={index}
          />
        ))}
        {stickers.map((sticker, index) => (
          <img
            key={sticker}
            src={`/landing/hero-trazo/${sticker}.svg`}
            alt=''
            className={s.sticker}
            data-position={index}
          />
        ))}
      </div>
      <WallpaperPicker />
    </div>
  )
}
