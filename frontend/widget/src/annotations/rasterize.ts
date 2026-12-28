import type { Screenshot, ViewportRect } from './types'

async function rasterize(svg: string): Promise<ImageBitmap | HTMLImageElement> {
  const blob = new Blob([svg], { type: 'image/svg+xml;charset=utf-8' })
  if (typeof createImageBitmap === 'function') {
    try {
      return await createImageBitmap(blob)
    } catch {
      // Fall through to an <img>, which some engines accept for foreignObject.
    }
  }

  const url = await new Promise<string>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result))
    reader.onerror = () => reject(new Error('cannot read SVG'))
    reader.readAsDataURL(blob)
  })
  return new Promise((resolve, reject) => {
    const image = new Image()
    image.onload = () => resolve(image)
    image.onerror = () => reject(new Error('cannot decode SVG'))
    image.src = url
  })
}

/** 将冻结的截图内容编码为可预览和保存的图像。 */
export async function encodeScreenshot(
  serialized: string,
  viewport: ViewportRect,
  dpr: number,
  missing: number,
): Promise<Screenshot> {
  const raster = await rasterize(serialized)
  const { width, height } = viewport
  const output = document.createElement('canvas')
  output.width = Math.max(1, Math.round(width * dpr))
  output.height = Math.max(1, Math.round(height * dpr))
  const context = output.getContext('2d')
  if (!context) throw new Error('canvas unavailable')
  context.drawImage(
    raster,
    viewport.left,
    viewport.top,
    width,
    height,
    0,
    0,
    output.width,
    output.height,
  )
  if ('close' in raster) raster.close()

  let dataUrl: string
  try {
    dataUrl = output.toDataURL('image/png')
  } catch {
    throw new Error('screenshot canvas is tainted')
  }

  return {
    status: missing ? 'partial' : 'ok',
    dataUrl,
    width,
    height,
    crop: { x: 0, y: 0, width: 1, height: 1 },
    ...(missing ? { missing: missing } : {}),
  }
}
