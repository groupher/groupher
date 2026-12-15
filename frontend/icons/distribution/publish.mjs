import { createHash } from 'node:crypto'

const mediaTypes = {
  svg: 'image/svg+xml',
  json: 'application/json',
  png: 'image/png',
  txt: 'text/plain',
}

const sha256 = (body) => createHash('sha256').update(body).digest('hex')

/**
 * Publishes a complete resource set through a conditional release pointer.
 * The store may keep old content-addressed objects for existing clients and rollback.
 */
export async function publishRelease({ store, resources, expected, verify }) {
  const release = {}
  for (const [path, body] of resources) {
    const mediaType = mediaTypes[path.split('.').pop()]
    if (!mediaType) throw new Error(`Unsupported resource type: ${path}`)
    const hash = sha256(body)
    const includedHash = /\.sprite\.([a-f0-9]{64})\.svg$/.exec(path)?.[1]
    if (includedHash && includedHash !== hash) throw new Error(`Wrong resource hash: ${path}`)

    const key = `objects/${mediaType.split('/')[1]}/${hash}`
    let uploaded = await store.read(key)
    if (!uploaded) {
      await store.putImmutable(key, body)
      uploaded = await store.read(key)
    }
    if (!uploaded || sha256(uploaded) !== hash) throw new Error(`Upload verification failed: ${path}`)
    if (!includedHash) release[path] = { hash, mediaType }
  }
  const previous = await store.readCurrent()
  if (previous?.etag !== expected) throw new Error('Icon release changed during publication')
  const prior = previous ? JSON.parse(previous.body) : {}
  const retained = Object.fromEntries(
    Object.entries(prior).filter(([path]) => path.endsWith('.svg')),
  )
  const etag = await store.compareAndSwap(
    expected,
    JSON.stringify({ ...retained, ...release }) + '\n',
  )
  if (!etag) throw new Error('Icon release changed during publication')

  try {
    await verify(release)
  } catch (error) {
    const newStableFiles = Object.fromEntries(
      Object.entries(release).filter(([path]) => path.endsWith('.svg') && !Object.hasOwn(prior, path)),
    )
    const restored = await store.compareAndSwap(
      etag,
      JSON.stringify({ ...newStableFiles, ...prior }) + '\n',
    )
    if (!restored) {
      throw new Error('Icon release verification failed and another release owns the pointer', {
        cause: error,
      })
    }
    throw error
  }
  return etag
}
