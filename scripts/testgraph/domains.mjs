import { readFileSync } from 'node:fs'

// 与 monitor-run.exs 共用完整模块名，按模块边界匹配 MFA。
export const domainModules = JSON.parse(readFileSync(new URL('./domains.json', import.meta.url)))
for (const modules of Object.values(domainModules)) Object.freeze(modules)
Object.freeze(domainModules)

/** 按完整模块名和点分隔符匹配调用，避免命中同名前缀。 */
export const matchesMethod = (modules, method) =>
  modules.some((module) => method.startsWith(module + '.'))
