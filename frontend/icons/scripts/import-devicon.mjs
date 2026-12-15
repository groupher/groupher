import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFile, mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { DEV_LOGOS } from '../iconhub/dev.ts'
import { inspectLogoSvg } from './logo-svg.mjs'

const [archive, historical] = process.argv.slice(2)
if (!archive || !historical) throw new Error('Usage: node import-devicon.mjs <archive> <framermotion.svg>')

const icons = new URL('../providers/', import.meta.url)
const { devicon: source } = JSON.parse(await readFile(new URL('catalog.json', icons), 'utf8'))
const checksum = (bytes, algorithm, encoding) =>
  createHash(algorithm).update(bytes).digest(encoding)
if ('sha512-' + checksum(await readFile(archive), 'sha512', 'base64') !== source.integrity) {
  throw new Error('Devicon archive does not match the provider lock')
}
const historicalSvg = await readFile(historical, 'utf8')
if (checksum(historicalSvg, 'sha256', 'hex') !== source.historical.framermotion.sha256) {
  throw new Error('Historical Framer Motion SVG does not match the provider lock')
}

const directory = await mkdtemp(join(tmpdir(), 'groupher-devicon-'))
const staged = new URL('.devicon-import/', icons)
try {
  execFileSync('tar', ['-xzf', archive, '-C', directory])
  await mkdir(staged)
  for (const name of DEV_LOGOS) {
    const file = name + '-original.svg'
    const upstream = name === 'framermotion'
      ? historicalSvg
      : await readFile(join(directory, 'package/icons', name, file), 'utf8')
    let svg = upstream.replace(/^<\?xml version="1\.0" encoding="UTF-8"\?>\s*/, '')
    if (name === 'vim') svg = svg.replace(' xlink:href="#vim-original-path3620"', '')
    svg = svg.replaceAll('\r\n', '\n').trimEnd() + '\n'
    inspectLogoSvg(svg, file)
    await writeFile(new URL(file, staged), svg)
  }
  await rename(staged, new URL('devicon/', icons))
  await copyFile(join(directory, 'package/LICENSE'), new URL(source.notice, icons))
} finally {
  await rm(directory, { recursive: true, force: true })
  await rm(staged, { recursive: true, force: true })
}
