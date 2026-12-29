import { test, expect } from 'bun:test'
import { buildSchema } from 'graphql'
import { differences, report } from './report-public-contract.mjs'

const operations = {
  'Query.search': { effect: 'read', action: 'search.read' },
  'Query.other': { effect: 'read', action: 'search.read' }
}
const source = `
  type Query { search(page: Int = 1): [Result!]!, other: Item }
  union Result = Item | Group
  type Item { title: String }
  type Group { items(size: Int = 5): [Item] }
`
const baseline = report(buildSchema(source), operations)

for (const [from, to] of [
  ['[Result!]!', '[Result!]'],
  ['page: Int = 1', 'page: Int = 2'],
  ['size: Int = 5', 'size: Int = 9'],
  ['size: Int = 5', 'size: Int = 5, filter: String'],
  ['Item | Group', 'Group']
]) {
  test('detects ' + from + ' -> ' + to, () => {
    const after = report(buildSchema(source.replace(from, to)), operations)
    expect(differences(baseline, after)).toEqual(['Query.search'])
  })
}
