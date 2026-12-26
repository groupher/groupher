import { keyFor, refFields, registryInventory } from './registry.mjs'
import { discover, readRegistry } from './validate.mjs'

if (import.meta.main) {
  const entries = readRegistry()
  const { rows, errors, units } = registryInventory(discover(), entries)
  for (const { source, title, key, scenarios } of rows) {
    console.log(
      `${key ?? '缺少执行键'} → ${scenarios.join(', ') || '未登记'}\n  ${source}  ${title}`,
    )
  }
  console.log(
    `${rows.length} 条用例，${entries.length} 个场景，${rows.filter((row) => row.scenarios.length > 1).length} 条共享用例`,
  )
  for (const check of ['ssr', 'sql', 'bundle', 'load', 'system']) {
    const owners = new Map()
    for (const entry of entries) {
      for (const ref of entry.checks?.[check]?.[refFields[check]] ?? []) {
        const key = keyFor(check, entry.id, ref)
        const ids = owners.get(key) ?? []
        owners.set(key, [...ids, entry.id])
      }
    }
    for (const [key, ids] of owners) {
      console.log(
        `${check} / ${key} → ${ids.join(', ')}\n  ${units[check].get(key)?.source ?? '缺少定义'}`,
      )
    }
  }
  for (const entry of entries) {
    for (const item of entry.requirements ?? []) {
      if (!item.steps.length) console.log(`system / 缺口 → ${entry.id} · ${item.name}`)
    }
  }
  if (errors.length) {
    console.error(errors.join('\n'))
    process.exitCode = 1
  }
}
