import { is } from 'drizzle-orm'
import { getTableConfig, PgTable } from 'drizzle-orm/pg-core'
import { expect, it } from 'vitest'

import * as schema from './schema'

it('uses type for classifications in persisted Press column names', () => {
  const violations: string[] = []
  for (const table of Object.values(schema)) {
    if (!is(table, PgTable)) continue
    const { name, columns } = getTableConfig(table)
    for (const column of columns) {
      if (/kind/i.test(column.name)) violations.push(`${name}.${column.name}`)
    }
  }
  expect(violations).toEqual([])
})
