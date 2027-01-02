import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const contractUrl = new URL('../public-cache.json', import.meta.url)
const fixtureUrl = new URL('../fixtures/public-cache-tags-v1.json', import.meta.url)

/** 核对模板与共同样本；不依赖任一运行时的标签实现。 */
export function validatePublicCacheTemplate(contract, fixture) {
  if (!Number.isInteger(contract.version) || contract.version !== fixture.version) {
    throw new Error('public-cache: template and fixture version mismatch')
  }
  const templates = contract.tagTemplates
  if (!templates || typeof templates !== 'object' || Array.isArray(templates)) {
    throw new Error('public-cache: tagTemplates must be an object')
  }
  if (!Array.isArray(fixture.vectors)) throw new Error('public-cache: vectors must be an array')
  const covered = new Set()
  for (const [index, vector] of fixture.vectors.entries()) {
    const { type, input, expected } = vector
    if (!Object.hasOwn(templates, type)) {
      throw new Error(`public-cache: vector ${index} has unknown type ${type}`)
    }
    if (typeof templates[type] !== 'string')
      throw new Error(`public-cache: invalid template ${type}`)
    const actual = templates[type].replace(/\{([^{}]+)\}/g, (_, parameter) => {
      if (!input || !Object.hasOwn(input, parameter) || input[parameter] == null) {
        throw new Error(`public-cache: ${type} missing placeholder parameter ${parameter}`)
      }
      return String(input[parameter])
    })
    if (actual !== expected) {
      throw new Error(
        `public-cache: ${type} expected ${JSON.stringify(expected)}, template renders ${JSON.stringify(actual)}`,
      )
    }
    covered.add(type)
  }
  for (const type of Object.keys(templates)) {
    if (!covered.has(type)) throw new Error(`public-cache: template ${type} has no sample`)
  }
  if (covered.size === 0) throw new Error('public-cache: no templates or samples')
}

/** 读取权威模板和共同样本；文件缺失、JSON 无效或契约不一致时抛出错误。 */
export function checkPublicCacheTemplate() {
  validatePublicCacheTemplate(
    JSON.parse(readFileSync(contractUrl, 'utf8')),
    JSON.parse(readFileSync(fixtureUrl, 'utf8')),
  )
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  try {
    checkPublicCacheTemplate()
    console.log('PASS public-cache:template')
  } catch (error) {
    console.error(error.message)
    process.exitCode = 1
  }
}
