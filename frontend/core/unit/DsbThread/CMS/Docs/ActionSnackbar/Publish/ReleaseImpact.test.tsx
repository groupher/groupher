import { fireEvent, render, screen } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import ReleaseImpact from './ReleaseImpact'

vi.mock('~/ui/Modal', () => ({ default: ({ children }: { children: ReactNode }) => children }))
vi.mock('~/hooks/useTwBelt', () => ({
  default: () => ({
    cn: (...classes: string[]) => classes.join(' '),
    fg: () => '',
    hover: () => '',
    primary: () => '',
  }),
}))

it('shows the changed public audience and allows cancellation without publishing', () => {
  const cancel = vi.fn()
  const confirm = vi.fn()
  render(
    <ReleaseImpact
      impact={{
        token: 'new-preview',
        public: true,
        willBePublic: true,
        publicArticleIds: ['doc-1'],
        articleIds: ['doc-1', 'doc-2'],
        locations: ['Home / SDK'],
      }}
      refreshed
      onCancel={cancel}
      onConfirm={confirm}
    />,
  )
  expect(screen.getByRole('alertdialog')).toHaveTextContent('公开范围已变化')
  expect(screen.getByText('已镜像至公开社区')).toHaveClass('text-red-500')
  expect(screen.getByText('发布后将公开')).toHaveClass('text-red-500')
  expect(screen.getByRole('list')).toHaveTextContent('Home / SDK')
  fireEvent.click(screen.getByRole('button', { name: '取消' }))
  expect(cancel).toHaveBeenCalledOnce()
  expect(confirm).not.toHaveBeenCalled()
})
