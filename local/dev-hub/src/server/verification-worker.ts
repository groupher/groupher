import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { join } from 'node:path'
import { parentPort, workerData } from 'node:worker_threads'

import { readVerifications } from '../../../../scripts/verification/reader.mjs'

// 只把已知路径摘要解析为当前仓库的相对源码名，已移除或异常的文件保留摘要。
function compiledFiles(root: string, keys: string[]) {
  const mapped = new Map<string, string>()
  try {
    const files = execFileSync(
      'git',
      ['ls-files', '--cached', '--others', '--exclude-standard', '-z', '--', 'lib', 'dev', 'test'],
      { cwd: join(root, 'backend/api'), encoding: 'utf8', maxBuffer: 8388608 },
    )
    for (const name of files.split('\0')) {
      if (!/^(?:lib|dev|test)\/(?:[a-z0-9_]+\/)*[a-z0-9_]+\.exs?$/.test(name) || name.length > 240)
        continue
      mapped.set(createHash('sha256').update(JSON.stringify(name)).digest('hex'), name)
    }
  } catch {
    return keys
  }
  return keys.map((key) => mapped.get(key) ?? key)
}

// 工作区摘要和归档校验包含同步文件读取，不能阻塞 Hub 的控制请求和心跳。
const { root, query } = workerData
const result = await readVerifications(root, query)
if (result && 'snapshot' in result && result.snapshot.timeline?.compiled?.length) {
  result.compiledFiles = compiledFiles(root, result.snapshot.timeline.compiled)
}
parentPort?.postMessage(result)
