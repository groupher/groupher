import { createHash } from 'node:crypto'
import { readFile, readdir } from 'node:fs/promises'
import { join, resolve } from 'node:path'

import { GetObjectCommand, PutObjectCommand, S3Client } from '@aws-sdk/client-s3'

import { iconResourcePath } from './paths.ts'
import { publishRelease } from './publish.mjs'
import { releaseInput } from './release-input.mjs'

const { ICONS_R2_ACCOUNT_ID, ICONS_R2_BUCKET, ICONS_RELEASE_ORIGIN } = process.env
const [directory, ...extra] = process.argv.slice(2)
if (
  !directory ||
  extra.length ||
  !ICONS_R2_ACCOUNT_ID ||
  !ICONS_R2_BUCKET ||
  !ICONS_RELEASE_ORIGIN
) {
  throw new Error(
    'Usage: configure ICONS_R2_ACCOUNT_ID, ICONS_R2_BUCKET and ICONS_RELEASE_ORIGIN, then pass the release directory',
  )
}
if (!/^[a-f\d]{32}$/.test(ICONS_R2_ACCOUNT_ID)) throw new Error('Invalid R2 account ID')

const origin = new URL(ICONS_RELEASE_ORIGIN)
if (origin.protocol !== 'https:' || origin.href !== origin.origin + '/') {
  throw new Error('ICONS_RELEASE_ORIGIN must be an HTTPS origin')
}

const client = new S3Client({
  region: 'auto',
  endpoint: `https://${ICONS_R2_ACCOUNT_ID}.r2.cloudflarestorage.com`,
  requestChecksumCalculation: 'WHEN_REQUIRED',
  responseChecksumValidation: 'WHEN_REQUIRED',
})
const bucket = ICONS_R2_BUCKET

const get = async (key) => {
  try {
    return await client.send(new GetObjectCommand({ Bucket: bucket, Key: key }))
  } catch (error) {
    if (error.$metadata?.httpStatusCode === 404) return undefined
    throw error
  }
}
const put = async (key, body, expected) => {
  try {
    const result = await client.send(
      new PutObjectCommand({
        Bucket: bucket,
        Key: key,
        Body: body,
        ...(expected ? { IfMatch: expected } : { IfNoneMatch: '*' }),
      }),
    )
    if (!result.ETag) throw new Error(`Missing R2 ETag for ${key}`)
    return result.ETag
  } catch (error) {
    if (error.$metadata?.httpStatusCode === 412) return undefined
    throw error
  }
}

const store = {
  putImmutable: (key, body) => put(key, body),
  read: async (key) => (await get(key))?.Body?.transformToByteArray(),
  async readCurrent() {
    const result = await get('current.json')
    if (!result) return undefined
    return {
      etag: result.ETag,
      body: await result.Body.transformToString(),
      uploadedAt: result.LastModified?.getTime(),
    }
  },
  compareAndSwap: (expected, body) => put('current.json', body ?? '{}\n', expected),
}

async function* collect(root, prefix = '') {
  const files = await readdir(root, { withFileTypes: true })
  for (const item of files.sort((a, b) => a.name.localeCompare(b.name, 'en'))) {
    const pathname = prefix + '/' + item.name
    const source = join(root, item.name)
    if (item.isDirectory()) yield* collect(source, pathname)
    else {
      if (!item.isFile() || !iconResourcePath('/icons' + pathname)) {
        throw new Error(`Unexpected asset in release: ${pathname}`)
      }
      yield [pathname, await readFile(source)]
    }
  }
}

const resources = new Map()
for await (const [path, body] of collect(resolve(directory))) resources.set(path, body)
const manifestBytes = resources.get('/manifest.json')
if (!manifestBytes) throw new Error('Missing manifest.json')
const manifest = JSON.parse(manifestBytes)
const sprites = Object.values(manifest).flatMap(({ sprite }) => (sprite ? [sprite] : []))
for (const sprite of sprites) {
  if (!resources.has(sprite)) throw new Error(`Manifest references missing ${sprite}`)
}

async function verify(_assets, signal) {
  for (const path of ['/manifest.json', ...sprites, '/logos.sprite.svg']) {
    const response = await fetch(new URL(path, origin), {
      redirect: 'error',
      cache: 'no-cache',
      signal,
    })
    const body = Buffer.from(await response.arrayBuffer())
    if (!response.ok || !body.equals(resources.get(path)))
      throw new Error(`Public probe failed: ${path}`)
    const etag = '"' + createHash('sha256').update(body).digest('hex') + '"'
    const conditional = await fetch(new URL(path, origin), {
      headers: { 'if-none-match': etag },
      signal,
    })
    if (conditional.status !== 304) throw new Error(`ETag probe failed: ${path}`)
  }
}

const expected = (await store.readCurrent())?.etag
await publishRelease({ store, resources, expected, verify, inputHash: releaseInput('resources') })
console.log(`Verified ${resources.size} icon resources at ${origin.origin}`)
