/**
 * 在本地私有目录保存 Docs 图片及删除标记。
 *
 * Assets Hub -> private-doc-images -> 原图或零字节删除标记
 */
import { link, mkdir, readFile, rename, unlink, writeFile } from 'node:fs/promises'
import path from 'node:path'

import type { DocImageStore } from './doc-images'

/** 用原子重命名写入零字节删除标记，阻止其他进程迟到的上传。 */
export const localDocImages = (root: string): DocImageStore => {
  const directory = path.join(root, 'private-doc-images')
  const file = (key: string) => path.join(directory, key)
  const publish = async (key: string, bytes: Uint8Array, discard: boolean) => {
    await mkdir(directory, { recursive: true, mode: 0o700 })
    const temp = path.join(directory, '.tmp-' + crypto.randomUUID())
    let renamed = false
    try {
      await writeFile(temp, bytes, { flag: 'wx', mode: 0o600 })
      if (discard) {
        await rename(temp, file(key))
        renamed = true
      } else {
        await link(temp, file(key))
      }
      return true
    } catch (error) {
      if (!discard && (error as NodeJS.ErrnoException).code === 'EEXIST') return false
      throw error
    } finally {
      if (!renamed)
        await unlink(temp).catch((error: NodeJS.ErrnoException) => {
          if (error.code !== 'ENOENT') throw error
        })
    }
  }

  return {
    async get(key) {
      try {
        const bytes = await readFile(file(key))
        return bytes.byteLength ? bytes : null
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code === 'ENOENT') return null
        throw error
      }
    },
    putIfAbsent: (key, bytes) => publish(key, bytes, false),
    async discard(key) {
      await publish(key, new Uint8Array(), true)
    },
  }
}
