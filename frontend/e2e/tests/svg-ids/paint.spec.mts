import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import { expect, test } from '@playwright/test'
import react from '@vitejs/plugin-react'
import sharp from 'sharp'
import { build } from 'vite'

const fixtureDir = path.dirname(fileURLToPath(import.meta.url))
const styles = `
  body { margin: 16px; background: #1f2024; color: white; --color-primary-custom: #bb82ff }
  section { display: grid; grid-template-columns: repeat(2, 380px); gap: 16px; margin-bottom: 16px }
  section svg { display: block; width: 380px; height: 190px; background: #272932 }
`

async function changedPixels(
  before: Buffer,
  after: Buffer,
  clip: { left: number; top: number; width: number; height: number },
) {
  const [left, right] = await Promise.all(
    [before, after].map((image) => sharp(image).extract(clip).removeAlpha().raw().toBuffer()),
  )
  let changed = 0
  for (let index = 0; index < left.length; index += 3) {
    if (
      Math.abs(left[index] - right[index]) > 4 ||
      Math.abs(left[index + 1] - right[index + 1]) > 4 ||
      Math.abs(left[index + 2] - right[index + 2]) > 4
    )
      changed++
  }
  return changed
}

test('repeated charts and decorative lines paint their own gradients before and after hydration', async ({
  page,
}, testInfo) => {
  const output = testInfo.outputPath('build')
  await build({
    configFile: false,
    logLevel: 'error',
    plugins: [react()],
    build: {
      outDir: output,
      ssr: path.join(fixtureDir, 'ssr.tsx'),
      rollupOptions: { output: { entryFileNames: 'ssr.mjs' } },
    },
  })
  await build({
    configFile: false,
    logLevel: 'error',
    plugins: [react()],
    define: { 'process.env.NODE_ENV': JSON.stringify('development') },
    build: {
      outDir: output,
      emptyOutDir: false,
      lib: {
        entry: path.join(fixtureDir, 'client.tsx'),
        name: 'SvgFixture',
        formats: ['iife'],
        fileName: 'client',
      },
    },
  })

  const { html } = await import(pathToFileURL(path.join(output, 'ssr.mjs')).href)
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  page.on('console', (event) => {
    if (event.type() === 'error') errors.push(event.text())
  })
  await page.setContent(`<style>${styles}</style><div id="root">${html}</div>`)
  const firstChart = page.getByRole('region', { name: 'TrendChart' }).locator('svg').first()
  await expect(firstChart.locator('path[fill="none"]')).toHaveCount(2)
  const definitions = page.locator('svg defs [id]')
  const serverIds = await definitions.evaluateAll((elements) => elements.map(({ id }) => id))
  expect(serverIds).toHaveLength(14)
  expect(new Set(serverIds).size).toBe(serverIds.length)
  await page.screenshot({ fullPage: true, path: testInfo.outputPath('server.png') })

  const beforeHydration = await firstChart.elementHandle()
  await page.addScriptTag({ path: path.join(output, 'client.iife.js') })
  expect(errors).toEqual([])
  await expect(page.locator('main')).toHaveAttribute('data-hydrated', 'true')
  expect(await firstChart.evaluate((element, before) => element === before, beforeHydration)).toBe(
    true,
  )
  expect(await definitions.evaluateAll((elements) => elements.map(({ id }) => id))).toEqual(
    serverIds,
  )
  expect(errors).toEqual([])
  await page.screenshot({ fullPage: true, path: testInfo.outputPath('hydrated.png') })

  const groups = await page.getByRole('region').all()
  expect(groups).toHaveLength(6)
  for (const group of groups) {
    const [first, second] = await group.locator('svg').all()
    const name = await group.getAttribute('aria-label')
    const before = await group.screenshot({ scale: 'css' })
    const origin = (await group.boundingBox())!
    const clips = await Promise.all(
      [first, second].map(async (svg) => {
        const bounds = (await svg.boundingBox())!
        return {
          left: Math.round(bounds.x - origin.x),
          top: Math.round(bounds.y - origin.y),
          width: Math.round(bounds.width),
          height: Math.round(bounds.height),
        }
      }),
    )
    // Compare both instances in one capture so scrolling cannot shift the painted pixels.
    await first.locator('defs').evaluate((defs) => defs.remove())
    const after = await group.screenshot({ scale: 'css' })
    expect(await changedPixels(before, after, clips[0]), `${name} first instance`).toBeGreaterThan(
      10,
    )
    expect(await changedPixels(before, after, clips[1]), `${name} second instance`).toBe(0)
  }
})
