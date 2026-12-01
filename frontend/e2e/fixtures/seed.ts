import { execFile } from 'node:child_process'
import { resolve } from 'node:path'
import { promisify } from 'node:util'

const exec = promisify(execFile)

export async function hub(...args: string[]): Promise<string> {
  const { stdout } = await exec('pnpm', ['--silent', 'devhub', ...args])
  return stdout.trim()
}

export async function seed<T>(run: string, ...args: string[]): Promise<T> {
  // Login stdout contains an access token. Never attach subprocess output to reports.
  try {
    const { stdout } = await exec('pnpm', ['--silent', 'seed', ...args, '--run', run, '--json'])
    const envelope = JSON.parse(stdout)
    if (envelope.run !== run || resolve(envelope.environment) !== process.cwd()) throw new Error()
    return envelope.result as T
  } catch {
    throw new Error(`Seed failed for ${args.slice(0, 2).join(' ')} (run ${run})`)
  }
}
