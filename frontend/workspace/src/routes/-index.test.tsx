import { expect, it, vi } from 'vitest'

import { Route } from './index'

vi.mock('@workspace/server/default-community', () => ({
  loadDefaultCommunity: async () => 'home',
}))

it('runs the community admission redirect from the Workspace root with only supported URL state', async () => {
  const beforeLoad = Route.options.beforeLoad as unknown as (
    input: Record<string, unknown>,
  ) => Promise<void>
  await expect(
    beforeLoad({
      location: {
        search: { lang: 'zh', mode: 'demo', unauthorizedFilter: 'secret' },
        hash: 'details',
      },
    }),
  ).rejects.toMatchObject({
    options: {
      to: '/$community/',
      params: { community: 'home' },
      search: { lang: 'zh', mode: 'demo' },
      hash: 'details',
    },
  })
})
