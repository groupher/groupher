import { createHash } from 'node:crypto'

const mediaTypes = {
  svg: 'image/svg+xml',
  json: 'application/json',
  png: 'image/png',
  txt: 'text/plain',
}

const isPersistedResource = (path) =>
  /^\/(?:phosphor|lucide|heroicons|fa|devicon)\/[a-z0-9-]+\.svg$/.test(path) ||
  /^\/licenses\/(?:Phosphor|Lucide|Heroicons|FontAwesome|Devicon)\.txt$/.test(path)

const keep = (resources) =>
  Object.fromEntries(Object.entries(resources).filter(([path]) => isPersistedResource(path)))

const sha256 = (body) => createHash('sha256').update(body).digest('hex')

/**
 * Publishes a complete resource set through a conditional release pointer.
 * The store may keep old content-addressed objects for existing clients and rollback.
 */
export async function publishRelease({ store, resources, expected, verify, inputHash }) {
  const release = {}
  const upload = async ([path, body]) => {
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
    return includedHash ? undefined : [path, { hash, mediaType }]
  }
  const entries = [...resources]
  const parallelUploads = 24
  for (let offset = 0; offset < entries.length; offset += parallelUploads) {
    const batch = await Promise.all(entries.slice(offset, offset + parallelUploads).map(upload))
    for (const result of batch) {
      if (result) release[result[0]] = result[1]
    }
  }

  const previous = await store.readCurrent()
  if (previous?.etag !== expected) throw new Error('Icon release changed during publication')
  const prior = previous ? JSON.parse(previous.body) : { assets: {} }
  let lastVerified = prior.lastVerified
  let baseline = { assets: {} }
  if (prior.verified) {
    baseline = prior
    lastVerified = sha256(previous.body)
    await store.putImmutable(`releases/${lastVerified}`, previous.body)
  } else if (lastVerified) {
    const body = await store.read(`releases/${lastVerified}`)
    if (!body || sha256(body) !== lastVerified) throw new Error('Verified rollback release is unavailable')
    baseline = JSON.parse(Buffer.from(body).toString('utf8'))
  }
  const candidate = {
    inputHash,
    verified: false,
    lastVerified,
    assets: { ...keep(prior.assets), ...release },
  }
  const etag = await store.compareAndSwap(expected, JSON.stringify(candidate) + '\n')
  if (!etag) throw new Error('Icon release changed during publication')

  try {
    await verify(release)
  } catch (error) {
    const newPaths = { ...prior.assets, ...release }
    const carried = keep(
      Object.fromEntries(Object.entries(newPaths).filter(([path]) => !Object.hasOwn(baseline.assets, path))),
    )
    const rollback = { ...baseline, assets: { ...carried, ...baseline.assets } }
    const restored = await store.compareAndSwap(etag, JSON.stringify(rollback) + '\n')
    if (!restored) {
      throw new Error('Icon release verification failed and another release owns the pointer', {
        cause: error,
      })
    }
    throw error
  }
  const verified = await store.compareAndSwap(
    etag,
    JSON.stringify({ ...candidate, verified: true }) + '\n',
  )
  if (!verified) throw new Error('Icon release changed while verifying availability')
  return verified
}
