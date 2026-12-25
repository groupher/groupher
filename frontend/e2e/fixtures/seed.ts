import { execFile } from 'node:child_process'
import { resolve } from 'node:path'
import { promisify } from 'node:util'

export const repoRoot = resolve(__dirname, '../../..')

const exec = promisify(execFile)

export async function hub(...args: string[]): Promise<string> {
  const { stdout } = await exec('pnpm', ['--silent', 'devhub', ...args], { cwd: repoRoot })
  return stdout.trim()
}

export async function seed<T>(run: string, ...args: string[]): Promise<T> {
  return runSeed<T>(run, args)
}

/** Sends a seed write with the selected fixture identity. */
export async function seedAs<T>(run: string, token: string, ...args: string[]): Promise<T> {
  return runSeed<T>(run, args, token)
}

async function runSeed<T>(run: string, args: string[], token?: string): Promise<T> {
  // Login stdout contains an access token. Never attach subprocess output to reports.
  // Use the same checkout-verified Dev Hub CLI as pnpm seed without nested pnpm processes per fixture.
  const { stdout } = await exec(
    'bun',
    ['local/dev-hub/src/server/cli.ts', 'seed', ...args, '--run', run, '--json'],
    {
      cwd: repoRoot,
      ...(token ? { env: { ...process.env, GROUPHER_USER_TOKEN: token } } : {}),
    },
  ).catch((error: { stderr?: string }) => {
    const code = error.stderr?.match(/"error"\s*:\s*"([a-z][a-z0-9_]{0,80})"/)?.[1]
    throw new Error(
      `Seed ${args.slice(0, 2).join(' ')} failed for ${run} (${code || 'command_failed'})`,
    )
  })
  let envelope
  try {
    envelope = JSON.parse(stdout)
  } catch {
    throw new Error(`Invalid seed response for ${run}`)
  }
  if (
    envelope?.run !== run ||
    typeof envelope.environment !== 'string' ||
    resolve(envelope.environment) !== repoRoot
  )
    throw new Error(`Seed response came from another checkout or run (${run})`)
  return envelope.result as T
}
