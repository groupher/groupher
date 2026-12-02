import { keys } from 'ramda'

import { COLOR } from '~/const/colors'
import { DSB_ROUTE } from '~/const/route'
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

const INTROS = {
  [DSB_ROUTE.APPEARANCE]: {
    demo: LayoutTab,
    title: 'landing.dashboard.appearance.title',
    desc: 'landing.dashboard.appearance.desc',
    color: COLOR.PURPLE,
    icon: LayoutSVG,

    items: [
      'landing.dashboard.appearance.feature.0',
      'landing.dashboard.appearance.feature.1',
      'landing.dashboard.appearance.feature.2',
      'landing.dashboard.appearance.feature.3',
      'landing.dashboard.appearance.feature.4',
      'landing.dashboard.appearance.feature.5',
      'landing.dashboard.appearance.feature.6',
    ],
  },

  [DSB_ROUTE.POST]: {
    demo: CMSTab,
    title: 'landing.dashboard.post.title',
    desc: 'landing.dashboard.post.desc',
    color: COLOR.BLUE,
    icon: CMSSVG,

    items: [
      'landing.dashboard.post.feature.0',
      'landing.dashboard.post.feature.1',
      'landing.dashboard.post.feature.2',
      'landing.dashboard.post.feature.3',
      'landing.dashboard.post.feature.4',
      'landing.dashboard.post.feature.5',
      'landing.dashboard.post.feature.6',
    ],
  },

  [DSB_ROUTE.SEO]: {
    demo: SeoTab,
    title: 'landing.dashboard.seo.title',
    desc: 'landing.dashboard.seo.desc',
    color: COLOR.CYAN,
    icon: SpiderSVG,
    iconClass: 'size-8 opacity-40',

    items: [
      'landing.dashboard.seo.feature.0',
      'landing.dashboard.seo.feature.1',
      'landing.dashboard.seo.feature.2',
      'landing.dashboard.seo.feature.3',
      'landing.dashboard.seo.feature.4',
      'landing.dashboard.seo.feature.5',
    ],
  },

  [DSB_ROUTE.TAGS]: {
    demo: TagsTab,
    title: 'landing.dashboard.tags.title',
    desc: 'landing.dashboard.tags.desc',
    color: COLOR.GREEN,
    icon: HashTagBoldSVG,

    items: [
      'landing.dashboard.tags.feature.0',
      'landing.dashboard.tags.feature.1',
      'landing.dashboard.tags.feature.2',
      'landing.dashboard.tags.feature.3',
      'landing.dashboard.tags.feature.4',
      'landing.dashboard.tags.feature.5',
    ],
  },

  [DSB_ROUTE.ADMINS]: {
    demo: AdminsTab,
    title: 'landing.dashboard.admins.title',
    desc: 'landing.dashboard.admins.desc',
    color: COLOR.RED,
    icon: AdminSVG,

    items: [
      'landing.dashboard.admins.feature.0',
      'landing.dashboard.admins.feature.1',
      'landing.dashboard.admins.feature.2',
      'landing.dashboard.admins.feature.3',
      'landing.dashboard.admins.feature.4',
      'landing.dashboard.admins.feature.5',
      'landing.dashboard.admins.feature.6',
    ],
  },

  [DSB_ROUTE.CLASSIC]: {
    demo: LinksTab,
    title: 'landing.dashboard.header.title',
    desc: 'landing.dashboard.header.desc',
    color: COLOR.BROWN,
    icon: IntroHeaderFooterSVG,

    items: [
      'landing.dashboard.header.feature.0',
      'landing.dashboard.header.feature.1',
      'landing.dashboard.header.feature.2',
      'landing.dashboard.header.feature.3',
      'landing.dashboard.header.feature.4',
      'landing.dashboard.header.feature.5',
    ],
  },

  [DSB_ROUTE.INOUT]: {
    demo: ImportTab,
    title: 'landing.dashboard.inout.title',
    desc: 'landing.dashboard.inout.desc',
    color: COLOR.YELLOW,
    icon: IntroInoutSVG,
    iconClass: 'size-8 opacity-80',

    items: [
      'landing.dashboard.inout.feature.0',
      'landing.dashboard.inout.feature.1',
      'landing.dashboard.inout.feature.2',
      'landing.dashboard.inout.feature.3',
      'landing.dashboard.inout.feature.4',
      'landing.dashboard.inout.feature.5',
      'landing.dashboard.inout.feature.6',
    ],
  },

  [DSB_ROUTE.WIDGETS]: {
    title: '嵌入集成',
    desc: '三方平台导入内容 / 信息通知',
    color: COLOR.YELLOW,
    icon: IntroInoutSVG,
    iconClass: 'size-8 opacity-80',

    items: [
      '主流平台内容一键导入',
      'Markdown / CSV 等手动导入',
      '主流 IM 平台通知机器人',
      'webhook 通知机制',
      'RSS 内容输出',
      '邮件精准通知',
      '多种高模板自定义',
    ],
  },

  [DSB_ROUTE.ANALYSIS]: {
    title: '统计分析',
    desc: '三方平台导入内容 / 信息通知',
    color: COLOR.YELLOW,
    icon: IntroInoutSVG,
    iconClass: 'size-8 opacity-80',

    items: [
      '主流平台内容一键导入',
      'Markdown / CSV 等手动导入',
      '主流 IM 平台通知机器人',
      'webhook 通知机制',
      'RSS 内容输出',
      '邮件精准通知',
      '多种高模板自定义',
    ],
  },
} as const

export const SECTIONS = keys(INTROS).filter(
  (key) => key !== DSB_ROUTE.WIDGETS && key !== DSB_ROUTE.ANALYSIS,
)

export default INTROS
