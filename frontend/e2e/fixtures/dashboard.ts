import { randomUUID } from 'node:crypto'

import { expect, type Page } from '@playwright/test'
import { print, type DocumentNode } from 'graphql'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
} from '../../../packages/contracts/src/auth'

/** Send a dashboard mutation from the current page with the product's cookie and CSRF contract. */
export async function updateDashboard(
  page: Page,
  document: DocumentNode,
  variables: Record<string, unknown>,
) {
  const result = await page.evaluate(
    async ({ query, variables, csrfHeader, csrfValue }) => {
      const response = await fetch('/api/graphql', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', [csrfHeader]: csrfValue },
        body: JSON.stringify({ query, variables }),
      })
      return { status: response.status, payload: await response.json() }
    },
    {
      query: print(document),
      variables: { ...variables, commandId: randomUUID() },
      csrfHeader: GROUPHER_AUTH_CSRF_HEADER,
      csrfValue: GROUPHER_AUTH_CSRF_VALUE,
    },
  )
  expect(result.payload.errors).toBeUndefined()
  expect(result.status).toBe(200)
  expect(result.payload.data).toBeTruthy()
  return result.payload.data
}
