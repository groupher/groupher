import { readFile } from 'node:fs/promises'
import https from 'node:https'
import path from 'node:path'

import { runPortless } from '../portless.ts'
import { ciSeedDatabase, scenarioPorts } from './ci.ts'

/** Use the job's HTTP loopback in Actions or the checkout's trusted Portless HTTPS endpoint. */
export async function publish(root: string, token: string, command: object): Promise<Response> {
  if (!/^groupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost$/.test(root))
    throw new Error('Invalid local Publisher environment.')
  if (process.env.CI === 'true') {
    ciSeedDatabase()
    return fetch(`http://127.0.0.1:${scenarioPorts.community}/api/content/publish`, {
      method: 'POST',
      redirect: 'error',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(command),
      signal: AbortSignal.timeout(60000),
    })
  }
  const { stateDir } = JSON.parse(await runPortless(['doctor', '--json']))
  const ca = await readFile(path.join(stateDir, 'ca.pem'))
  const url = new URL('/api/content/publish', `https://community.${root}`)
  return new Promise((resolve, reject) => {
    const request = https.request(
      url,
      {
        ca,
        method: 'POST',
        signal: AbortSignal.timeout(60_000),
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      },
      (response) => {
        const chunks: Buffer[] = []
        response.on('data', (chunk: Buffer) => chunks.push(chunk))
        response.on('error', reject)
        response.on('end', () =>
          resolve(new Response(Buffer.concat(chunks), { status: response.statusCode })),
        )
      },
    )
    request.on('error', reject)
    request.end(JSON.stringify(command))
  })
}
