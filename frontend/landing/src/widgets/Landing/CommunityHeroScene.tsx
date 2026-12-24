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

const PALETTES = {
  feedback: ['#d3c1f6', '#fac6d7', '#ffe09c'],
  hardware: ['#bbd5eb', '#ffbbae', '#ffe4bf'],
  travel: ['#a3d7d8', '#b2cff4', '#ffcd98'],
  gaming: ['#b8e7ed', '#f8b6bf', '#d5bff9'],
  inspiration: ['#afd4fa', '#d6ecad', '#ffe99c'],
  learning: ['#ffdaa5', '#ffb9a6', '#b4d9de'],
  creative: ['#e9cba8', '#c5d4aa', '#ffbf98'],
  software: ['#c9e4b9', '#a6d6c4', '#fbe3ab'],
  growth: ['#a7d8c4', '#b3d5fa', '#d9ec94'],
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
        <CommunityBackdrop colors={PALETTES[key]} seed={offset} />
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
