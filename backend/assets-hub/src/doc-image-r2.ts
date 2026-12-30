/**
 * 在专用 R2 桶内隔离 Docs 图片。
 *
 * Worker -> DOC_IMAGES_BUCKET -> 原图或零字节删除标记
 */
import { docImageLimit, type DocImageStore } from './doc-images'

/** 按对象键条件创建原图，删除时无条件覆盖为零字节标记。 */
export const r2DocImages = (bucket: Env['DOC_IMAGES_BUCKET']): DocImageStore => ({
  async get(key) {
    const object = await bucket.get(key)
    if (!object || !object.size || object.size > docImageLimit) return null
    return new Uint8Array(await new Response(object.body).arrayBuffer())
  },
  async putIfAbsent(key, bytes) {
    const result = await bucket.put(key, bytes, {
      onlyIf: { etagDoesNotMatch: '*' },
      httpMetadata: { contentType: 'image/png' },
    })
    return result !== null
  },
  async discard(key) {
    await bucket.put(key, new Uint8Array(), {
      httpMetadata: { contentType: 'application/octet-stream' },
    })
  },
})
