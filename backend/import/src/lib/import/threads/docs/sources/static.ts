/**
 * 从配置文本提取静态导航，动态内容交由调用方处理诊断。
 * 配置路径与文本 -> JSON、YAML 或静态语法解析 -> 配置值
 */
import { parse } from '@babel/parser'
import YAML from 'yaml'

import { asRecord } from '../analyzer/helpers'
import { parseStaticConfig, UNSUPPORTED_STATIC_VALUE } from '../analyzer/staticConfig'
import { ContractError } from '../contracts'

const wrappers = new Set([
  'defineConfig',
  'defineConfigWithTheme',
  'withPwa',
  'starlight',
  'defineDocs',
])

/** 仅提取被静态声明的导航。读取 AST 节点的原始文本，不加载模块或调用配置函数。 */
export function staticConfig(text: string, configPath: string, warn: (message: string) => void) {
  if (configPath.endsWith('.json')) return JSON.parse(text) as unknown
  if (/\.ya?ml$/.test(configPath)) return YAML.parse(text, { maxAliasCount: 0 }) as unknown
  const { body } = parse(text, { sourceType: 'module', plugins: ['typescript', 'jsx'] }).program
  let source = text
  const slice = (node: { start?: number | null; end?: number | null }) =>
    text.slice(node.start!, node.end!)
  const bindings = new Set<string>()
  const functions = new Set(
    body.flatMap((statement) =>
      statement.type === 'FunctionDeclaration' && statement.id ? [statement.id.name] : [],
    ),
  )
  const scan = (node: unknown, depth: number) => {
    if (!node || typeof node !== 'object') return
    if (depth > 64) throw new ContractError(configPath, 'configuration exceeds depth 64')
    const value = asRecord(node)
    if (
      value?.type === 'SpreadElement' ||
      value?.type === 'ObjectMethod' ||
      (value?.type === 'ObjectProperty' && value.computed)
    ) {
      warn('配置含动态属性或展开项，需核对遗漏的导航')
    }
    if (value?.type === 'CallExpression') {
      const callee = asRecord(value.callee)
      const name = String(callee?.name ?? '')
      if (!wrappers.has(name) && !functions.has(name)) warn('无法确认动态调用结果')
    }
    for (const item of Object.values(node)) scan(item, depth + 1)
  }
  scan(body, 0)
  for (const statement of body) {
    const decl = statement.type === 'ExportNamedDeclaration' ? statement.declaration : statement
    if (decl?.type === 'VariableDeclaration') {
      for (const binding of decl.declarations) {
        if (binding.id.type === 'Identifier' && binding.init) {
          bindings.add(binding.id.name)
        }
      }
    }
    if (
      statement.type === 'ExpressionStatement' &&
      statement.expression.type === 'AssignmentExpression'
    ) {
      const { left, right } = statement.expression
      if (slice(left) === 'module.exports')
        source = text.slice(0, statement.start!) + 'export default ' + slice(right)
    }
    if (statement.type !== 'FunctionDeclaration' || !statement.id) continue
    const returned = statement.body.body.find((item) => item.type === 'ReturnStatement')
    const value = returned?.argument
    if (
      value?.type === 'CallExpression' &&
      value.callee.type === 'MemberExpression' &&
      value.callee.object.type === 'ArrayExpression' &&
      slice(value.callee.property) === 'map'
    ) {
      // 只保留静态数组，折叠状态和其他映射结果须在 Review 中确认。
      const items = slice(value.callee.object)
      source = source.replace(
        slice(statement),
        'function ' + statement.id.name + '(){return ' + items + '}',
      )
      warn('静态数组包含动态映射，分组及顺序需要确认')
    }
  }
  if (
    bindings.has('sidebar') &&
    !body.some((s) => s.type === 'ExportDefaultDeclaration') &&
    source === text
  ) {
    source = text + '\nexport default {sidebar}'
  }
  if (
    body.some(
      (s) =>
        s.type === 'ExportDefaultDeclaration' &&
        s.declaration.type === 'CallExpression' &&
        (s.declaration.callee.type !== 'Identifier' || !wrappers.has(s.declaration.callee.name)),
    )
  ) {
    throw new ContractError(configPath, 'unsupported dynamic export')
  }
  const result = parseStaticConfig(source, configPath)
  let count = 0
  const inspect = (value: unknown, depth: number) => {
    if (++count > 50000) throw new ContractError(configPath, 'configuration exceeds size limit')
    if (depth > 32) throw new ContractError(configPath, 'navigation exceeds depth 32')
    if (value === UNSUPPORTED_STATIC_VALUE) warn('配置包含无法静态确定的值')
    else if (Array.isArray(value)) value.forEach((item) => inspect(item, depth + 1))
    else if (asRecord(value))
      Object.values(asRecord(value)!).forEach((item) => inspect(item, depth + 1))
  }
  inspect(result, 0)
  return result
}
