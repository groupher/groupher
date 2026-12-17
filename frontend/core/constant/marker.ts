import { getIconFilePath } from '@groupher/icons/iconhub'

import { valueKeyedEnum } from '~/lib/enumValues'
import { MarkerType } from '~/lib/graphql/generated/enums'
import type { TMarkerValue } from '~/spec'

import { COLOR, RAINBOW_COLOR_HEX, RAINBOW_LITE_COLOR_HEX } from './colors'
import THEME from './theme'

export const MARKER = valueKeyedEnum(MarkerType)

export const DEFAULT_PAGE_MARKER: TMarkerValue = {
  type: MARKER.ICON,
  provider: 'phosphor',
  name: 'file-text',
  src: getIconFilePath('phosphor', 'file-text'),
}

export const DEFAULT_LINK_MARKER: TMarkerValue = {
  type: MARKER.ICON,
  provider: 'lucide',
  name: 'external-link',
  src: getIconFilePath('lucide', 'external-link'),
}

export const DEFAULT_PIN_MARKER: TMarkerValue = {
  ...DEFAULT_LINK_MARKER,
  appearance: {
    [THEME.LIGHT]: {
      color: RAINBOW_COLOR_HEX[THEME.LIGHT][COLOR.BLUE],
      bg: RAINBOW_LITE_COLOR_HEX[THEME.LIGHT][COLOR.BLUE],
    },
    [THEME.DARK]: {
      color: RAINBOW_COLOR_HEX[THEME.DARK][COLOR.BLUE],
      bg: RAINBOW_LITE_COLOR_HEX[THEME.DARK][COLOR.BLUE],
    },
  },
}

export const DEFAULT_GROUP_MARKER: TMarkerValue = {
  type: MARKER.ICON,
  provider: 'lucide',
  name: 'folder',
  src: getIconFilePath('lucide', 'folder'),
}
