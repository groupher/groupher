import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { openGithubEnvironment } from '../../../scenarios/support/environment/github.ts'
import { newRun, reserveRecovery } from '../../../scenarios/support/environment/recovery.ts'
import type { LocalContext } from '../../../scenarios/support/environment/runner.ts'

export const key = 'bs2.github.identity'
export const environment = 'github'
export const seedUsers = ['member', 'reader']
export const steps = ['wrong-version', 'identity', 'concurrent-admission', 'redaction']

/** 受管夹具只校验运行设施，不登记业务覆盖。 */
export async function run(
  step: (name: string, check: () => Promise<void>) => Promise<void>,
  context: LocalContext,
) {
  const query = await readFile('backend/api/sdk/gql/user/current_user.gql', 'utf8')
  const read = async (alias: string) =>
    (
      await (
        await context.actor(alias)
      ).graphql<{
        sessionState: { isValid: boolean; user: { login: string } | null }
      }>(query)
    ).sessionState
  await step('wrong-version', async () => {
    await assert.rejects(openGithubEnvironment(process.cwd(), '0'.repeat(40)), /版本不符/)
  })
  await step('identity', async () => {
    const aliases = ['owner', 'member', 'reader']
    const users = await Promise.all(aliases.map(read))
    assert.ok(users.every((user) => user.isValid && user.user?.login))
    assert.equal(new Set(users.map((user) => user.user?.login)).size, 3)
    assert.equal((await read('guest')).isValid, false)
    const again = await Promise.all(aliases.map(read))
    assert.deepEqual(again, users)
  })
  await step('concurrent-admission', async () => {
    const target = await openGithubEnvironment(process.cwd(), process.env.SCENARIO_HEAD!)
    await assert.rejects(
      reserveRecovery(target, { plan: 'a'.repeat(64), key, run: newRun() }),
      /已有运行或待回收记录/,
    )
  })
  await step('redaction', async () => {
    const actor = await context.actor('member')
    assert.deepEqual(Object.keys(actor).sort(), ['alias', 'close', 'graphql'])
    assert.equal(JSON.stringify(actor), '{"alias":"member"}')
  })
}
