import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

/** 读取当前受支持的 Mix 原生加载合同；未知过滤合同阻止调度，实际 runner 再用 Mix 独立核对。 */
export function backendInventory(root = process.cwd()) {
  const mix = readFileSync(join(root, 'backend/api/mix.exs'), 'utf8')
  const roots = ['test/', 'dev/seed/__test__/', 'dev/seed/cases/__test__/']
  const loader = mix
    .match(/defp current_test_file\?\(file\) do([\s\S]*?)\n\s*end/)?.[1]
    .replace(/\s+/g, '')
  if (
    !mix.includes('test_paths: ["test", "dev/seed/__test__", "dev/seed/cases/__test__"]') ||
    !mix.includes('test_load_filters: [&current_test_file?/1]') ||
    /\btest_pattern\s*:/.test(mix) ||
    loader !==
      'String.ends_with?(file,"_test.exs")andnotString.starts_with?(file,"test/performance/interaction_a0/")'
  )
    throw Error(
      'native Mix loader contract changed: use its authoritative inventory before changing planner policy',
    )
  const raw = execFileSync(
    'git',
    ['ls-files', '--cached', '--others', '--exclude-standard', '-z', 'backend/api'],
    { cwd: root, encoding: 'utf8' },
  )
    .split('\0')
    .filter((p) => p.endsWith('_test.exs'))
    .map((p) => p.replace(/^backend\/api\//, ''))
    .filter((p) => roots.some((prefix) => p.startsWith(prefix)))
    .sort()
  const excluded = raw.filter((p) => p.startsWith('test/performance/interaction_a0/'))
  const files = raw.filter((p) => !p.startsWith('test/performance/interaction_a0/'))
  if (!files.length) throw Error('empty backend native inventory')
  return { files, excluded, rawFiles: raw.length, helpers: roots.map((p) => `${p}test_helper.exs`) }
}

/** 动态库名只接受计划生成的能力片身份，保留测试库安全标识。 */
export function partitionDatabase(partition) {
  if (!/^(?:db|javascript)-[1-9]\d*$/.test(partition))
    throw Error('invalid backend partition database identity')
  return `groupher_ci_${partition.replaceAll('-', '_')}_test`
}
