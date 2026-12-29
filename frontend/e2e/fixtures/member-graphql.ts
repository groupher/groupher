import type { Page } from '@playwright/test'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
} from '../../../packages/contracts/src/auth'
import { expect } from './users'

async function graphql<T>(page: Page, query: string, variables: object = {}) {
  return (await page.evaluate(
    async ({ query, variables, csrf, value }) => {
      const response = await fetch('/graphql', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', [csrf]: value },
        body: JSON.stringify({ query, variables }),
      })
      return { status: response.status, body: await response.json() }
    },
    { query, variables, csrf: GROUPHER_AUTH_CSRF_HEADER, value: GROUPHER_AUTH_CSRF_VALUE },
  )) as {
    status: number
    body: { data?: T; errors?: Array<{ path?: string[]; extensions?: { code?: number } }> }
  }
}

export async function data<T>(page: Page, query: string, variables: object = {}) {
  const response = await graphql<T>(page, query, variables)
  expect(response.status).toBe(200)
  const errors = (response.body.errors ?? []).map(({ path, extensions }) => ({
    path,
    code: extensions?.code,
  }))
  expect(errors, query.match(/(?:query|mutation) (\w+)/)?.[1]).toEqual([])
  expect(response.body.data).toBeTruthy()
  return response.body.data!
}

export async function session(page: Page) {
  return (
    await data<{ sessionState: { isValid: boolean; user: { login: string } | null } }>(
      page,
      'query InboxSession { sessionState { isValid user { login } } }',
    )
  ).sessionState
}

export async function assertDenied(page: Page, query: string, variables: object) {
  const { status, body } = await graphql(page, query, variables)
  expect(status === 401 || status === 403 || Boolean(body.errors?.length)).toBe(true)
  expect(Object.values(body.data ?? {}).every((value) => value === null)).toBe(true)
}
