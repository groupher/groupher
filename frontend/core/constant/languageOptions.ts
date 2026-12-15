import GuardSVG from '@groupher/icons/artwork/EnGuard'
import HuaSVG from '@groupher/icons/artwork/Huaren'
import PandaSVG from '@groupher/icons/artwork/Panda'
import RussiaSVG from '@groupher/icons/artwork/Russia'
import SpainSVG from '@groupher/icons/artwork/Spain'

import type { TSelectOption } from '~/spec'

import { LOCALE } from './i18n'

export const LANGS_OPTIONS = [
  {
    label: 'English',
    value: LOCALE.EN,
    icon: GuardSVG,
  },
  {
    label: '简体中文',
    value: LOCALE.ZH,
    icon: PandaSVG,
  },
  {
    label: '繁体中文',
    value: LOCALE['ZH-HANT'],
    icon: HuaSVG,
  },
  {
    label: 'Русский',
    value: LOCALE.RU,
    icon: RussiaSVG,
  },
  {
    label: 'Español',
    value: LOCALE.ES,
    icon: SpainSVG,
  },
] as TSelectOption[]
