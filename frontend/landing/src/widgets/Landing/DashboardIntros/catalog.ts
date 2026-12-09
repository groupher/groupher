import INTROS, { SECTIONS } from './constant'

const visuals = SECTIONS.map((id) => ({ color: INTROS[id].color, icon: INTROS[id].icon }))
export const chapters = [
  {
    id: 'appearance',
    title: 'landing.gallery.appearance',
    ...visuals[0],
    accent: 0,
    cards: [
      'landing.gallery.appearance.0',
      'landing.gallery.appearance.1',
      'landing.gallery.brand',
      'landing.gallery.navigation',
    ],
  },
  {
    id: 'cms',
    title: 'landing.gallery.cms',
    ...visuals[1],
    accent: 1,
    cards: [
      'landing.gallery.cms.library',
      'landing.gallery.cms.sync',
      'landing.gallery.cms.publish',
      'landing.gallery.cms.discussion',
    ],
  },
  {
    id: 'admins',
    title: 'landing.gallery.admins',
    ...visuals[4],
    accent: 2,
    cards: [
      'landing.gallery.admins.0',
      'landing.gallery.admins.2',
      'landing.gallery.review',
      'landing.gallery.review.2',
    ],
  },
  {
    id: 'imports',
    title: 'landing.gallery.imports',
    ...visuals[6],
    accent: 3,
    cards: [
      'landing.gallery.imports.0',
      'landing.gallery.imports.1',
      'landing.gallery.imports.3',
      'landing.gallery.imports.4',
    ],
  },
  {
    id: 'integrations',
    title: 'landing.gallery.integrations',
    ...visuals[5],
    accent: 0,
    cards: [
      'landing.gallery.widgets',
      'landing.gallery.integrations.0',
      'landing.gallery.integrations.1',
      'landing.gallery.alerts',
    ],
  },
  {
    id: 'seo',
    title: 'landing.gallery.seo',
    ...visuals[2],
    accent: 1,
    cards: [
      'landing.gallery.seo.0',
      'landing.gallery.seo.1',
      'landing.gallery.seo.2',
      'landing.gallery.seo.4',
    ],
  },
  {
    id: 'workspace',
    title: 'landing.gallery.workspace',
    ...visuals[3],
    accent: 2,
    cards: [
      'landing.gallery.domain',
      'landing.gallery.assets',
      'landing.gallery.board',
      'landing.gallery.insights',
    ],
  },
  { id: 'classic', title: 'landing.gallery.classic', ...visuals[5], accent: 3, cards: [] },
] as const
export type ChapterSpec = (typeof chapters)[number]
