import { readFile } from 'node:fs/promises'
import https from 'node:https'
import path from 'node:path'

import { runPortless } from '../portless.ts'
import { ciSeedDatabase, scenarioPorts } from './ci.ts'

/** The formal Publisher endpoint selected by the fixture's managed environment. */
export function publisherEndpoint(root: string): URL {
  if (!/^groupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost$/.test(root))
    throw new Error('Invalid local Publisher environment.')
  return process.env.CI === 'true'
    ? new URL(`http://127.0.0.1:${scenarioPorts.community}/api/content/publish`)
    : new URL('/api/content/publish', `https://community.${root}`)
}

/** Use the job's HTTP loopback in Actions or the checkout's trusted Portless HTTPS endpoint. */
export async function publish(root: string, token: string, command: object): Promise<Response> {
  const url = publisherEndpoint(root)
  if (process.env.CI === 'true') {
    ciSeedDatabase()
    return fetch(url, {
      method: 'POST',
      redirect: 'error',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(command),
      signal: AbortSignal.timeout(60000),
    })
  }
  const { stateDir } = JSON.parse(await runPortless(['doctor', '--json']))
  const ca = await readFile(path.join(stateDir, 'ca.pem'))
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
