import { COVER_SCENES, type TCoverScene } from '../../../const/coverScenes'
import { useCoverScene } from '../../../stores/coverScene/context'
import useSalon from '../salon/covers_preview/wallpaper_tile'
import useWallpaperHoverPan from './useWallpaperHoverPan'
import { getWallpaperTileMotion } from './wallpaperTileMotion'
import WallpaperTileVisual from './WallpaperTileVisual'

const MOTION_BY_SCENE = getWallpaperTileMotion(COVER_SCENES)

type TProps = {
  scene: TCoverScene
}

export default function StaticWallpaperTile({ scene }: TProps) {
  const s = useSalon()
  const { scene: active, selectScene } = useCoverScene()
  const hoverDistance = -Math.sign(MOTION_BY_SCENE[scene.id].imagePanDistance) * 5
  const { pan, setHovered } = useWallpaperHoverPan(hoverDistance)

  return (
    <button
      type='button'
      className={s.rail}
      aria-pressed={scene.id === active.id}
      data-scene-id={scene.id}
      data-wallpaper-type-light={scene.wallpaper.light.type}
      data-wallpaper-type-dark={scene.wallpaper.dark.type}
      aria-label={`Preview ${scene.label}`}
      onClick={() => selectScene(scene.id)}
      onMouseEnter={() => setHovered(true)}
      onMouseLeave={() => setHovered(false)}
    >
      <WallpaperTileVisual scene={scene} panDistance={5} imagePan={pan} />
    </button>
  )
}
