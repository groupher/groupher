import type { TCommunity } from '~/spec'

import { parseDashboard } from './parse'

it('bootstraps both layout defaults when dashboard data is absent', () => {
  const dashboard = parseDashboard({} as TCommunity)
  expect(dashboard).toMatchObject({
    pagiMode: 'PAGE',
    pagiMobileMode: 'INFINITE_SCROLL',
    pagiRevision: 0,
    contentShadow: false,
  })
  expect(dashboard).not.toHaveProperty('original')
})

it('normalizes both GraphQL preferences without losing the revision', () => {
  const dashboard = parseDashboard({
    dashboard: { pagiMode: 'LOAD_MORE', pagiMobileMode: 'PAGE', pagiRevision: 7 },
  } as unknown as TCommunity)

  expect(dashboard).toMatchObject({
    pagiMode: 'LOAD_MORE',
    pagiMobileMode: 'PAGE',
    pagiRevision: 7,
  })
  expect(dashboard).not.toHaveProperty('original')
})
