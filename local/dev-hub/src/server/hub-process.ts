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

/** PID 必须与启动时间一起核验，防止 PID 被其他进程复用。 */
export async function processStartTime(pid: number): Promise<string> {
  const { stdout } = await execFileAsync('ps', ['-o', 'lstart=', '-p', String(pid)])
  const time = Date.parse(stdout.trim())
  if (!Number.isFinite(time)) throw new Error('Cannot verify the Hub process start time.')
  return new Date(time).toISOString()
}
