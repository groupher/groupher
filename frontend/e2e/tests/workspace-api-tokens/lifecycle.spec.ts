import { readFile, rm } from 'node:fs/promises'

import { expect, test } from '@playwright/test'

import { exerciseApiToken } from '../../fixtures/api-token-lifecycle'

test('a Lord issues, uses and revokes a community API token', async ({
  page,
  baseURL,
  request,
  context,
}) => {
  const sessionPath = '.playwright/api-token-session'
  const session = await readFile(sessionPath, 'utf8')
  await rm(sessionPath)
  await context.addCookies([{ name: 'groupher-auth.token', value: session, url: baseURL! }])
  await page.goto('/home/third-part/api-tokens?lang=en')
  await exerciseApiToken(page, request, 'http://127.0.0.1:4001/graphql')
})
