import { execFile } from 'node:child_process'
import { promisify } from 'node:util'

const execFileAsync = promisify(execFile)

/** 区分进程退出与无权查询，避免将权限错误当作已退出。 */
export function isHubProcessAlive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ESRCH') return false
    throw error
  }
}

/** PID 与 UTC 启动时间共同确认进程身份，避免测试与服务的时区差异。 */
export async function processStartTime(pid: number): Promise<string> {
  const { stdout } = await execFileAsync('ps', ['-o', 'lstart=', '-p', String(pid)], {
    env: { ...process.env, TZ: 'UTC', LC_ALL: 'C' },
  })
  const time = Date.parse(`${stdout.trim()} UTC`)
  if (!Number.isFinite(time)) throw new Error('Cannot verify the Hub process start time.')
  return new Date(time).toISOString()
}
