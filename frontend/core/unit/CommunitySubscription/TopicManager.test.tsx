import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'

import TopicManager from './TopicManager'

const request = vi.hoisted(() => vi.fn())
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/ui/Buttons/Button', () => ({ default: 'button' }))

test('话题写入失败后重试复用命令，确认后读回，切换账号隔离条件', async () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const topic = {
    conditionId: '3',
    subscriptionId: '2',
    revision: 1,
    paused: false,
    emailEnabled: false,
    keyword: 'Docker',
    field: 'FULL_TEXT',
  }
  let saved = false
  let failed = false
  request.mockImplementation(async (_, variables, { accountScope }) => {
    if (!variables.action) return { ownPostTopics: saved && accountScope === 'a' ? [topic] : [] }
    if (!failed) {
      failed = true
      throw new Error('timeout')
    }
    saved = true
    if (variables.action === 'ENABLE_EMAIL' || variables.action === 'DISABLE_EMAIL') {
      topic.emailEnabled = variables.action === 'ENABLE_EMAIL'
      topic.revision += 1
    }
    return { updatePostTopic: { current: [topic], receipt: topic } }
  })
  const panel = (accountScope: string) => (
    <QueryClientProvider client={client}>
      <TopicManager key={accountScope} accountScope={accountScope} community='xx' />
    </QueryClientProvider>
  )
  const view = render(panel('a'))
  fireEvent.change(await screen.findByLabelText('关键词'), { target: { value: 'Docker' } })
  const submit = screen.getByText('新建话题订阅')
  fireEvent.click(submit)
  await screen.findByRole('alert')
  await waitFor(() => expect((submit as HTMLButtonElement).disabled).toBe(false))
  fireEvent.click(submit)
  await screen.findByText(/全文 · Docker/)
  const writes = request.mock.calls.filter(([, variables]) => variables.action)
  expect(writes).toHaveLength(2)
  expect(writes[0][1]).toEqual(writes[1][1])
  fireEvent.click(screen.getByText('开启邮件提醒'))
  fireEvent.click(await screen.findByText('关闭邮件提醒'))
  await screen.findByText('开启邮件提醒')
  const mail = request.mock.calls.filter(([, variables]) => variables.action?.endsWith('_EMAIL'))
  expect(
    mail.map(([, { action, conditionId, revision }]) => [action, conditionId, revision]),
  ).toEqual([
    ['ENABLE_EMAIL', '3', 1],
    ['DISABLE_EMAIL', '3', 2],
  ])
  view.rerender(panel('b'))
  await screen.findByLabelText('关键词')
  expect(screen.queryByText(/全文 · Docker/)).toBeNull()
})
