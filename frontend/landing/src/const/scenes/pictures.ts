import { WALLPAPER_TYPE } from '~/const/wallpaper'

import {
  BASE_APPEARANCE,
  BASE_THEME_PRESET,
  defineScene,
  picture,
  preview,
  publishedProfiles,
} from './shared'

const pictureScene = (source: string) => {
  const cover = picture(source)
  const wallpaper = {
    type: WALLPAPER_TYPE.PATTERN,
    source,
    cover,
    preview: preview(source),
    assets: publishedProfiles(cover),
  }
  return defineScene({
    id: source,
    label: source.replaceAll('-', ' '),
    themePreset: BASE_THEME_PRESET,
    appearance: BASE_APPEARANCE,
    wallpaper: { light: wallpaper, dark: wallpaper },
  })
}

export const leftPictures = [
  'backiee-12',
  'mint-2',
  'backiee-8',
  'openscreen-wallpaper13',
  'backiee-14',
  'sports-park',
  'backiee-1',
  'mint-1',
  'backiee-17',
  'backiee-10',
].map(pictureScene)

export const rightPictures = [
  'backiee-7',
  'starry-tide',
  'backiee-2',
  'backiee-15',
  'mp_teal',
  'backiee-9',
  'backiee-18',
  'sports-riverside',
  'backiee-5',
  'backiee-11',
].map(pictureScene)
