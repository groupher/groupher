import { execFile } from 'node:child_process'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { promisify } from 'node:util'

export async function ciUsers(run: string): Promise<Record<string, string>> {
  const directory = await mkdtemp(path.join(tmpdir(), 'groupher-e2e-'))
  const file = path.join(directory, 'sessions.json')
  try {
    await promisify(execFile)(
      'mix',
      ['run', '--no-start', '../../frontend/e2e/ci/seed.exs', 'users', run, file],
      {
        cwd: path.resolve('backend/api'),
        maxBuffer: 8 * 1024 * 1024,
      },
    )
    return JSON.parse(await readFile(file, 'utf8'))
  } finally {
    await rm(directory, { recursive: true, force: true })
  }
}
