import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import { ContentPublishError } from '~/lib/contentPublisher'

import S from '../schema'
import BodySetting from './BodySetting'

const mocks = vi.hoisted(() => ({
  accountScope: 'actor:editor',
  browserGraphQLRequest: vi.fn(),
  saveArticleBodyWorkingCopy: vi.fn(),
  toast: vi.fn(),
}))

vi.mock('~/graphql/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('~/graphql/client')>()),
  browserGraphQLRequest: mocks.browserGraphQLRequest,
}))
vi.mock('~/hooks/useViewingArticle', () => ({
  default: () => ({
    article: { id: 'article-id', title: 'Published title' },
    articlePath: { community: 'community', innerId: '42', thread: 'POST' },
  }),
}))
vi.mock('~/lib/artimentPublisher', () => ({
  saveArticleBodyWorkingCopy: mocks.saveArticleBodyWorkingCopy,
}))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: mocks.accountScope }) }))
vi.mock('~/ui/Toaster', () => ({ toast: mocks.toast }))
vi.mock('~/unit/RichEditor', () => ({
  default: ({
    defaultValue,
    onChange,
  }: {
    defaultValue: unknown[]
    onChange: (value: unknown[]) => void
  }) => (
    <textarea
      aria-label='正文'
      defaultValue={JSON.stringify(defaultValue)}
      onChange={(event) =>
        onChange([{ type: 'p', children: [{ text: event.currentTarget.value }] }])
      }
    />
  ),
}))
vi.mock('~/ui/Buttons/Button', () => ({
  default: ({ children, disabled, onClick }: React.ComponentProps<'button'>) => (
    <button type='button' disabled={disabled} onClick={onClick}>
      {children}
    </button>
  ),
}))
vi.mock('./salon/body_setting', () => ({
  default: () => ({
    back: 'back',
    editor: 'editor',
    error: 'error',
    footer: 'footer',
    note: 'note',
    wrapper: 'wrapper',
  }),
}))

const bodyJson = JSON.stringify([{ type: 'p', children: [{ text: 'Current body' }] }])
const workingCopy = {
  articleWorkingCopies: [
    { id: 'copy-id', articleId: 'article-id', scopeType: 'default', revision: 3, bodyJson },
  ],
}

beforeEach(() => {
  mocks.accountScope = 'actor:editor'
  mocks.browserGraphQLRequest.mockReset().mockResolvedValue(workingCopy)
  mocks.saveArticleBodyWorkingCopy.mockReset().mockResolvedValue({ revision: 4 })
  mocks.toast.mockReset()
})

describe('BodySetting', () => {
  it('publishes only a saved revision with its observed public head and retries the same command after a lost response', async () => {
    let revision = 2
    const attempts: Array<Record<string, unknown>> = []
    mocks.browserGraphQLRequest.mockImplementation(async (doc, input) => {
      if (doc === S.publishArticle) {
        attempts.push(input)
        if (attempts.length === 1) throw new TypeError('网络连接中断')
        revision = 3
        return { publishArticle: { snapshotId: 'new-snapshot' } }
      }
      return {
        articleWorkingCopies: [
          {
            ...workingCopy.articleWorkingCopies[0],
            publishedSnapshot: {
              id: 'old-snapshot',
              sourceWorkingCopyId: 'copy-id',
              sourceRevision: revision,
            },
          },
        ],
      }
    })
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={client}>
        <BodySetting onBack={vi.fn()} canPublish />
      </QueryClientProvider>,
    )
    const publish = await screen.findByRole('button', { name: '发布修改' })
    fireEvent.click(publish)
    await screen.findByText('网络连接中断')
    await waitFor(() => expect(publish).toBeEnabled())
    fireEvent.click(publish)
    await waitFor(() => expect(attempts).toHaveLength(2))
    expect(attempts[0]).toEqual({
      articleId: 'article-id',
      community: 'community',
      commandId: expect.any(String),
      source: { workingCopyId: 'copy-id', revision: 3 },
      expectedPublicSnapshotId: 'old-snapshot',
    })
    expect(attempts[1]).toEqual(attempts[0])
    await waitFor(() => expect(publish).toBeDisabled())
  })

  it('saves a changed note without editing the body and retries the same command', async () => {
    const notes = [
      { id: 'a', note: '甲' },
      { id: 'b', note: '乙' },
    ]
    mocks.browserGraphQLRequest.mockResolvedValue({
      articleWorkingCopies: [{ ...workingCopy.articleWorkingCopies[0], annotationNotes: notes }],
    })
    mocks.saveArticleBodyWorkingCopy.mockRejectedValueOnce(
      new ContentPublishError('unknown', { code: 'transport_unknown', status: 0 }),
    )
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>,
    )
    const fields = await screen.findAllByRole('textbox', { name: '标注短评' })
    fireEvent.change(fields[1], { target: { value: '更新' } })
    const save = screen.getByRole('button', { name: '保存正文' })
    fireEvent.click(save)
    await screen.findByRole('alert')
    fireEvent.click(save)
    await waitFor(() => expect(mocks.saveArticleBodyWorkingCopy).toHaveBeenCalledTimes(2))
    const first = mocks.saveArticleBodyWorkingCopy.mock.calls[0][0]
    expect(first.annotationNotes).toEqual([{ id: 'b', note: '更新' }])
    expect(first.value).toEqual(JSON.parse(bodyJson))
    expect(mocks.saveArticleBodyWorkingCopy.mock.calls[1][0]).toEqual(first)
  })

  it('saves the selected removal and leaves other annotations out of the patch', async () => {
    const source = {
      articleWorkingCopies: [
        {
          ...workingCopy.articleWorkingCopies[0],
          annotationNotes: [{ id: 'a', note: 'Original' }],
        },
      ],
    }
    mocks.browserGraphQLRequest.mockImplementation((_doc, variables) =>
      Promise.resolve(
        variables.target
          ? { widgetEditorItems: [{ id: 'a', label: 'Original', itemType: 'ANNOTATION' }] }
          : source,
      ),
    )
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>,
    )
    fireEvent.change(await screen.findByRole('textbox', { name: '标注短评' }), {
      target: { value: 'Discarded with item' },
    })
    const summary = await screen.findByText('编辑标注与附件')
    fireEvent.click(summary)
    await screen.findByRole('button', { name: '移除' })
    fireEvent.click(screen.getByRole('button', { name: '移除' }))
    expect(screen.queryByRole('textbox', { name: '标注短评' })).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '保存正文' }))
    await waitFor(() => expect(mocks.saveArticleBodyWorkingCopy).toHaveBeenCalledOnce())
    const [payload] = mocks.saveArticleBodyWorkingCopy.mock.calls[0]
    expect(payload.itemEdits).toEqual([{ id: 'a', itemType: 'ANNOTATION', remove: true }])
    expect(payload.annotationNotes).toBeUndefined()
    expect(payload.value).toEqual(JSON.parse(bodyJson))
  })

  it('saves only the changed body through the Article WorkingCopy publisher', async () => {
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>,
    )

    fireEvent.change(await screen.findByRole('textbox', { name: '正文' }), {
      target: { value: 'Updated body' },
    })
    const save = screen.getByRole('button', { name: '保存正文' })
    await waitFor(() => expect(save).toBeEnabled())
    fireEvent.click(save)

    await waitFor(() => expect(mocks.saveArticleBodyWorkingCopy).toHaveBeenCalledOnce())
    expect(mocks.saveArticleBodyWorkingCopy).toHaveBeenCalledWith(
      expect.objectContaining({
        articleId: 'article-id',
        community: 'community',
        revision: 3,
        value: [{ type: 'p', children: [{ text: 'Updated body' }] }],
        workingCopyId: 'copy-id',
        commandId: expect.any(String),
      }),
    )
    expect(mocks.toast).toHaveBeenCalledWith('正文已保存到默认编辑副本；公开版本未变')
  })

  it('preserves edits typed after the submitted body while a save is pending', async () => {
    let finish!: () => void
    mocks.saveArticleBodyWorkingCopy.mockImplementationOnce(
      () =>
        new Promise<void>((resolve) => {
          finish = resolve
        }),
    )
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>,
    )
    fireEvent.change(await screen.findByRole('textbox', { name: '正文' }), {
      target: { value: 'Submitted body' },
    })
    fireEvent.click(screen.getByRole('button', { name: '保存正文' }))
    await waitFor(() => expect(mocks.saveArticleBodyWorkingCopy).toHaveBeenCalledOnce())
    fireEvent.change(screen.getByRole('textbox', { name: '正文' }), {
      target: { value: 'Newer local body' },
    })
    await act(async () => finish())
    await waitFor(() =>
      expect(mocks.toast).toHaveBeenCalledWith('正文已保存到默认编辑副本；公开版本未变'),
    )
    expect(screen.getByRole('textbox', { name: '正文' })).toHaveValue(
      JSON.stringify([{ type: 'p', children: [{ text: 'Newer local body' }] }]),
    )
    expect(screen.getByRole('button', { name: '保存正文' })).toBeEnabled()
  })

  it('retries an unknown save with the original input and preserves later edits', async () => {
    mocks.saveArticleBodyWorkingCopy
      .mockRejectedValueOnce(
        new ContentPublishError('unknown', { code: 'transport_unknown', status: 0 }),
      )
      .mockResolvedValueOnce({ revision: 4 })
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>,
    )

    fireEvent.change(await screen.findByRole('textbox', { name: '正文' }), {
      target: { value: 'Submitted body' },
    })
    fireEvent.click(screen.getByRole('button', { name: '保存正文' }))
    await screen.findByRole('alert')
    fireEvent.change(screen.getByRole('textbox', { name: '正文' }), {
      target: { value: 'Later body' },
    })
    fireEvent.click(screen.getByRole('button', { name: '保存正文' }))

    await waitFor(() => expect(mocks.saveArticleBodyWorkingCopy).toHaveBeenCalledTimes(2))
    expect(mocks.saveArticleBodyWorkingCopy.mock.calls[1][0]).toEqual(
      mocks.saveArticleBodyWorkingCopy.mock.calls[0][0],
    )
    await waitFor(() =>
      expect(mocks.toast).toHaveBeenCalledWith('正文已保存到默认编辑副本；公开版本未变'),
    )
    expect(screen.getByRole('textbox', { name: '正文' })).toHaveValue(
      JSON.stringify([{ type: 'p', children: [{ text: 'Later body' }] }]),
    )
  })

  it('retries an unknown save after reverting to the loaded body', async () => {
    mocks.saveArticleBodyWorkingCopy
      .mockRejectedValueOnce(
        new ContentPublishError('unknown', { code: 'transport_unknown', status: 0 }),
      )
      .mockResolvedValueOnce({ revision: 4 })
    mocks.browserGraphQLRequest.mockResolvedValueOnce(workingCopy).mockResolvedValue({
      articleWorkingCopies: [
        {
          ...workingCopy.articleWorkingCopies[0],
          revision: 4,
          bodyJson: JSON.stringify([{ type: 'p', children: [{ text: 'Submitted body' }] }]),
        },
      ],
    })
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>,
    )
    const editor = await screen.findByRole('textbox', { name: '正文' })
    fireEvent.change(editor, { target: { value: 'Submitted body' } })
    fireEvent.click(screen.getByRole('button', { name: '保存正文' }))
    await screen.findByRole('alert')
    fireEvent.change(editor, { target: { value: 'Current body' } })
    expect(screen.getByRole('button', { name: '保存正文' })).toBeEnabled()
    fireEvent.click(screen.getByRole('button', { name: '保存正文' }))
    await waitFor(() => expect(mocks.saveArticleBodyWorkingCopy).toHaveBeenCalledTimes(2))
    expect(mocks.saveArticleBodyWorkingCopy.mock.calls[1][0]).toEqual(
      mocks.saveArticleBodyWorkingCopy.mock.calls[0][0],
    )
    await waitFor(() => expect(screen.getByRole('textbox', { name: '正文' })).toHaveValue(bodyJson))
    expect(screen.getByRole('button', { name: '保存正文' })).toBeEnabled()
  })

  it('does not reuse the previous account draft after an account switch', async () => {
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    const view = () => (
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>
    )
    const { rerender } = render(view())
    expect(await screen.findByRole('textbox', { name: '正文' })).toBeInTheDocument()
    mocks.accountScope = 'actor:outsider'
    mocks.browserGraphQLRequest.mockRejectedValue(new Error('Permission denied'))
    rerender(view())
    await waitFor(() =>
      expect(screen.queryByRole('textbox', { name: '正文' })).not.toBeInTheDocument(),
    )
    expect(await screen.findByRole('alert')).toHaveTextContent('默认编辑副本不可用')
    expect(mocks.browserGraphQLRequest).toHaveBeenCalledTimes(2)
  })

  it('refreshes the revision after a conflict while preserving the local body', async () => {
    mocks.browserGraphQLRequest.mockResolvedValueOnce(workingCopy).mockResolvedValueOnce({
      articleWorkingCopies: [
        {
          ...workingCopy.articleWorkingCopies[0],
          revision: 4,
          bodyJson: JSON.stringify([{ type: 'p', children: [{ text: 'Remote body' }] }]),
        },
      ],
    })
    mocks.saveArticleBodyWorkingCopy.mockRejectedValueOnce(
      new ContentPublishError('WorkingCopy changed', {
        code: 'revision_conflict',
        status: 409,
      }),
    )
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    render(
      <QueryClientProvider client={queryClient}>
        <BodySetting onBack={vi.fn()} />
      </QueryClientProvider>,
    )

    fireEvent.change(await screen.findByRole('textbox', { name: '正文' }), {
      target: { value: 'Updated body' },
    })
    fireEvent.click(screen.getByRole('button', { name: '保存正文' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('本地正文仍保留')
    expect(screen.getByRole('textbox', { name: '正文' })).toHaveValue(
      JSON.stringify([{ type: 'p', children: [{ text: 'Updated body' }] }]),
    )
    expect(screen.getByRole('button', { name: '保存正文' })).toBeEnabled()
    expect(mocks.browserGraphQLRequest).toHaveBeenCalledTimes(2)
  })
})
