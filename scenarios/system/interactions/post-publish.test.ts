import { expect, test } from 'bun:test'
import { run, steps } from './post-publish.system.ts'
import type { LocalContext } from '../../support/environment/runner.ts'

for (const title of ['System publication', 'wrong title']) {
  test(`本机发布只用独立访客核对同一文章 ${title}`, async () => {
    const observed: string[] = []
    const context = {
      community: 'local-fixture',
      publishPost: async (key: string, name: string) => {
        expect([key, name]).toEqual(['published', 'System publication'])
        return { articleId: 'public-id', snapshotId: 'snapshot-id' }
      },
      actor: async (alias: string) => {
        expect(alias).toBe('guest')
        return {
          graphql: async (query: string, variables: unknown) => {
            expect(query).toContain('query PagedPosts')
            expect(variables).toEqual({ filter: { community: 'local-fixture' }, thread: 'POST' })
            return { postPage: { entries: [{ id: 'public-id', innerId: '1', title }] } }
          },
        }
      },
    } as unknown as LocalContext
    const check = run(async (name, assertion) => {
      observed.push(name)
      await assertion()
    }, context)
    if (title === 'wrong title') await expect(check).rejects.toThrow()
    else await check
    expect(observed).toEqual(steps)
  })
}
