import type { LocalContext } from '../../../scenarios/support/environment/runner.ts'

export const key = 'bs2.github.interrupt'
export const environment = 'github'
export const seedUsers = ['member']
export const steps = ['ready', 'interrupt']

/** 只中断本轮测试子进程，外层独立进程复核记录和回收。 */
export async function run(
  step: (name: string, check: () => Promise<void>) => Promise<void>,
  context: LocalContext,
) {
  await step('ready', async () => {
    await context.actor('member')
  })
  await step('interrupt', async () => {
    process.kill(process.pid, 'SIGKILL')
  })
}
