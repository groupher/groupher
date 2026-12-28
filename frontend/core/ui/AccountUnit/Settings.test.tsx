import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'
import { directOperationKey } from '~/query/inboxOperation'

import DirectSettings from './DirectSettings'
import EmailSettings from './EmailSettings'

vi.mock('./salon/settings', () => ({ default: () => ({}) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/graphql/authoring', () => ({ graphql: (source: string) => source }))
vi.mock('~/stores/account/useAccountRequest', () => ({
  default: () => () => ({ accountScope: 'a', signal: new AbortController().signal }),
}))

const request = vi.mocked(browserGraphQLRequest)
const checkbox = () => screen.getByRole('checkbox')

afterEach(() => {
  cleanup()
  request.mockReset()
  sessionStorage.removeItem(directOperationKey('a'))
})

it('reuses the lost command and reads the current generation instead of the replayed result', async () => {
  const client = new QueryClient()
  const commands: unknown[] = []
  let generation = 0
  request.mockImplementation(async (query, variables, options) => {
    expect(options?.accountScope).toBe('a')
    if (String(query).includes('UpdateDirectPreferences')) {
      commands.push(variables)
      if (commands.length === 1) throw new Error('Response lost')
      generation = 2
      return { updateDirectPreferences: { enabled: false, generation: 1 } }
    }
    return { directPreferences: { enabled: true, generation } }
  })
  render(
    <QueryClientProvider client={client}>
      <DirectSettings scope='a' />
    </QueryClientProvider>,
  )
  fireEvent.click(await screen.findByRole('checkbox'))
  await screen.findByRole('alert')
  await waitFor(() => expect(checkbox()).toBeEnabled())
  fireEvent.click(checkbox())
  await waitFor(() => expect(commands).toHaveLength(2))
  expect(commands[0]).toMatchObject({
    enabled: false,
    generation: 0,
    commandId: expect.any(String),
  })
  expect(commands[1]).toEqual(commands[0])
  await waitFor(() => expect(checkbox()).toBeEnabled())
  expect(checkbox()).toBeChecked()
  expect(sessionStorage.getItem(directOperationKey('a'))).toBeNull()
})

it('requires separate verified email consent and writes the current revision only', async () => {
  const client = new QueryClient()
  let email = { verified: false, enabled: false, revision: 0 }
  request.mockImplementation(async (query, variables, options) => {
    expect(options?.accountScope).toBe('a')
    const operation = String(query)
    if (operation.includes('RequestEmailVerification')) {
      return { requestEmailVerification: { requested: true } }
    }
    if (operation.includes('ConfirmEmailVerification')) {
      expect(variables).toEqual({ token: 'local-token' })
      email = { ...email, verified: true, revision: 1 }
      return { confirmEmailVerification: email }
    }
    if (operation.includes('UpdateEmailPreferences')) {
      expect(variables).toEqual({ enabled: true, revision: 1 })
      email = { ...email, enabled: true, revision: 2 }
      return { updateEmailPreferences: email }
    }
    return { emailPreferences: email }
  })
  render(
    <QueryClientProvider client={client}>
      <EmailSettings scope='a' />
    </QueryClientProvider>,
  )
  expect(await screen.findByRole('checkbox')).toBeDisabled()
  fireEvent.click(screen.getByText('inbox.requestVerification'))
  await screen.findByText('inbox.requested')
  fireEvent.change(screen.getByLabelText('inbox.token'), { target: { value: 'local-token' } })
  fireEvent.click(screen.getByText('inbox.confirmVerification'))
  await screen.findByText('inbox.verified')
  expect(checkbox()).not.toBeChecked()
  fireEvent.click(checkbox())
  await waitFor(() => expect(checkbox()).toBeChecked())
  expect(
    request.mock.calls.filter(([query]) => String(query).includes('DirectPreferences')),
  ).toEqual([])
})
