import { readFile, writeFile } from 'node:fs/promises'

import sharp from 'sharp'

const root = new URL('../../../', import.meta.url)
const check = process.argv.includes('--check')

async function publish(path, bytes) {
  const target = new URL(path, root)
  if (!check) return writeFile(target, bytes)
  if (!(await readFile(target)).equals(bytes)) throw new Error(`Outdated Groupher asset: ${path}`)
}

async function raster(name, size) {
  const svg = new URL(`../logos/product/${name}.svg`, import.meta.url)
  return sharp(await readFile(svg))
    .resize(size, size)
    .png()
    .toBuffer()
}

// ICO 文件头与目录项后依次存放各尺寸的 PNG。
function favicon(images) {
  const header = Buffer.alloc(6 + images.length * 16)
  header.writeUInt16LE(1, 2)
  header.writeUInt16LE(images.length, 4)
  let offset = header.length
  for (const [index, { size, png }] of images.entries()) {
    const entry = 6 + index * 16
    header[entry] = header[entry + 1] = size
    header.writeUInt16LE(1, entry + 4)
    header.writeUInt16LE(32, entry + 6)
    header.writeUInt32LE(png.length, entry + 8)
    header.writeUInt32LE(offset, entry + 12)
    offset += png.length
  }
  return Buffer.concat([header, ...images.map(({ png }) => png)])
}

const brand = await raster('groupher', 512)
const lite = await raster('groupher-lite', 128)
const ico = favicon(
  await Promise.all(
    [16, 32, 48].map(async (size) => ({
      size,
      png: await raster('groupher-lite', size),
    })),
  ),
)
for (const app of [
  'frontend/landing',
  'frontend/community',
  'frontend/workspace',
  'frontend/apply',
  'infra/dev-gateway',
]) {
  await publish(`${app}/public/favicon.ico`, ico)
}
await publish('frontend/landing/public/groupher.png', brand)
await publish('frontend/workspace/public/groupher.png', brand)
await publish('frontend/landing/public/landing/products/groupher.png', lite)
