import { COLOR } from '~/const/colors'
import AdminSVG from '~/icons/Admin'
import CMSSVG from '~/icons/CMS'
import HashTagBoldSVG from '~/icons/HashTagLight'
import IntroHeaderFooterSVG from '~/icons/IntroHeaderFooter'
import IntroInoutSVG from '~/icons/IntroInout'
import LayoutSVG from '~/icons/Layout'
import SpiderSVG from '~/icons/Spider'

import AdminsTab from './AdminsTab'
import CMSTab from './CMSTab'
import ImportTab from './ImportTab'
import LayoutTab from './LayoutTab'
import LinksTab from './LinksTab'
import SeoTab from './SeoTab'
import TagsTab from './TagsTab'

export const chapters = [
  {
    id: 'appearance',
    title: 'landing.gallery.appearance',
    color: COLOR.PURPLE,
    icon: LayoutSVG,
    cards: [
      { key: 'landing.gallery.appearance.0', preview: LayoutTab },
      { key: 'landing.gallery.appearance.1' },
      { key: 'landing.gallery.navigation', widget: LinksTab },
      { key: 'landing.gallery.brand' },
    ],
  },
  {
    id: 'cms',
    title: 'landing.gallery.cms',
    color: COLOR.BLUE,
    icon: CMSSVG,
    cards: [
      { key: 'landing.gallery.cms.sync' },
      { key: 'landing.gallery.cms.library', widget: CMSTab },
      { key: 'landing.gallery.cms.tags', widget: TagsTab },
      { key: 'landing.gallery.cms.discussion' },
    ],
  },
  {
    id: 'admins',
    title: 'landing.gallery.admins',
    color: COLOR.RED,
    icon: AdminSVG,
    cards: [
      { key: 'landing.gallery.admins.0' },
      { key: 'landing.gallery.admins.2', widget: AdminsTab },
      { key: 'landing.gallery.review' },
      { key: 'landing.gallery.review.2' },
    ],
  },
  {
    id: 'imports',
    title: 'landing.gallery.imports',
    color: COLOR.YELLOW,
    icon: IntroInoutSVG,
    cards: [
      { key: 'landing.gallery.imports.0' },
      { key: 'landing.gallery.imports.1', widget: ImportTab },
      { key: 'landing.gallery.imports.3' },
      { key: 'landing.gallery.imports.4' },
    ],
  },
  {
    id: 'integrations',
    title: 'landing.gallery.integrations',
    color: COLOR.BROWN,
    icon: IntroHeaderFooterSVG,
    cards: [
      { key: 'landing.gallery.widgets' },
      { key: 'landing.gallery.integrations.0' },
      { key: 'landing.gallery.integrations.1' },
      { key: 'landing.gallery.alerts' },
    ],
  },
  {
    id: 'seo',
    title: 'landing.gallery.seo',
    color: COLOR.CYAN,
    icon: SpiderSVG,
    cards: [
      { key: 'landing.gallery.seo.0' },
      { key: 'landing.gallery.seo.1' },
      { key: 'landing.gallery.seo.2', widget: SeoTab },
      { key: 'landing.gallery.seo.4' },
    ],
  },
  {
    id: 'workspace',
    title: 'landing.gallery.workspace',
    color: COLOR.GREEN,
    icon: HashTagBoldSVG,
    cards: [
      { key: 'landing.gallery.domain' },
      { key: 'landing.gallery.assets' },
      { key: 'landing.gallery.board' },
      { key: 'landing.gallery.insights' },
    ],
  },
] as const
export type ChapterSpec = (typeof chapters)[number]
