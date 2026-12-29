import { render, screen, within } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import PageAnnotations from './PageAnnotations'

const { read } = vi.hoisted(() => ({ read: vi.fn() }))
vi.mock('@tanstack/react-query', () => ({
  useQuery: read,
  useQueryClient: () => ({}),
  useMutation: () => ({}),
}))
vi.mock('~/stores/account/hooks', () => ({
  default: () => ({ accountScope: null, loading: false }),
}))

it('uses the thread author number and maps its public key to the same color after reordering', () => {
  const mark = (id: string, number: number, opaqueAuthorKey: string) => ({
    id,
    note: id,
    publicAuthor: { nickname: '匿名', number, opaqueAuthorKey },
  })
  const rows = (pageAnnotations: ReturnType<typeof mark>[]) => ({
    data: { post: { pageAnnotations } },
  })
  read.mockReturnValue(rows([mark('A', 2, 'a'), mark('B', 2, 'a'), mark('C', 1, 'z')]))
  const view = render(<PageAnnotations community='home' innerId='42' />)
  const labels = screen.getAllByText('匿名 2')
  const color = (label: HTMLElement) =>
    label.querySelector<HTMLElement>('[aria-hidden]')?.style.backgroundColor
  const initial = color(labels[0])
  expect(initial).toBeTruthy()
  expect(color(labels[1])).toBe(initial)
  read.mockReturnValue(rows([mark('C', 1, 'z'), mark('A', 2, 'a')]))
  view.rerender(<PageAnnotations community='home' innerId='42' />)
  expect(color(screen.getByText('匿名 2'))).toBe(initial)
  read.mockReturnValue(rows([mark('D', 1, 'b')]))
  view.rerender(<PageAnnotations community='home' innerId='43' />)
  expect(color(within(view.container).getByText('匿名 1'))).not.toBe(initial)
})

it('links only locatable marks to their capture page and keeps the reply link', () => {
  const hostUrl = 'https://customer.example/cart#groupher-annotation=test'
  read.mockReturnValue({
    data: {
      post: {
        pageAnnotations: [
          { id: 'located', note: '购物车', hostUrl, commentInnerId: '7' },
          { id: 'history', note: '历史标注', hostUrl: null },
        ],
      },
    },
  })
  const view = render(<PageAnnotations community='home' innerId='42' />)
  const links = view.container.querySelectorAll('a')
  expect(Array.from(links, (link) => [link.textContent, link.getAttribute('href')])).toEqual([
    ['购物车', '/home/post/42#comment-7'],
    ['在宿主页面定位', hostUrl],
  ])
})
