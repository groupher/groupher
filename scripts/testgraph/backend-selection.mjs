import assert from 'node:assert/strict'

import { testPath } from './archive.mjs'

export const eventTargets = [
  'GroupherServer.EventHub.transaction/2',
  'GroupherServer.EventHub.Publication.transaction/2',
  'GroupherServer.EventHub.Runner.run/3',
  'GroupherServer.EventHub.Runner.consume/4',
  'GroupherServer.CMS.Command.Receipt.Runner.execute/8',
]

/** 仅按实际事务和唤醒入口的前后消费者并集及变更测试选测，保留未证明的完整义务。 */
export function select({ before, current, tests, files, targets: signatures = eventTargets }) {
  const known = new Set(files)
  const hits = [...before, ...current].filter(({ file }) => testPath(file))
  const direct = new Set(tests)
  const indirect = new Set()
  for (const { file, path } of hits) {
    assert(known.has(file) && signatures.includes(path.at(-1)))
    if (path.length === 1) direct.add(file)
    else indirect.add(file)
  }
  const selected = [...new Set([...direct, ...indirect])].sort()
  assert(
    selected.length && selected.length < files.length && selected.every((file) => known.has(file)),
  )
  return { selected, direct: [...direct].sort(), indirect: [...indirect].sort(), hits }
}
