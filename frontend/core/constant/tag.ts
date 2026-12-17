import { getIconFilePath } from '@groupher/icons/iconhub'

import type { TMarkerValue } from '~/spec'

import { MARKER } from './marker'

export const DEFAULT_TAG_MARKER = {
  type: MARKER.ICON,
  provider: 'lucide',
  name: 'tag',
  src: getIconFilePath('lucide', 'tag'),
} satisfies TMarkerValue
