import { describe, expect, it } from 'vitest'

import { ticketSourceHref, ticketSourcePath } from './ticketSourcePath'

const origin = 'https://community.example'

describe('Ticket source paths', () => {
  it.each(['POST', 'DOC', 'BLOG', 'CHANGELOG', 'TICKET'] as const)(
    'round trips a %s source through its public link',
    (parentThread) => {
      const parent = { parentThread, parentNumber: 7, parentSlug: 'docs', commentNumber: null }
      const href = ticketSourceHref('home', parent)
      expect(ticketSourcePath(href, 'home', origin)).toEqual({ parentThread, parentNumber: 7 })
    },
  )

  it('binds a specific comment through its local number, independent of the opaque source reference', () => {
    expect(
      ticketSourcePath('https://community.example/home/doc/7/docs#comment-42', 'home', origin),
    ).toEqual({ parentThread: 'DOC', parentNumber: 7, commentNumber: 42 })
  })

  it.each([
    '/other/post/7',
    '/home/post/0',
    '/home/post/7#comment-0',
    '/home/post/7#comment-2147483648',
    '/home/doc/3',
    '/home/post/7/extra',
    '/home/ticket/3#comment-1',
    'https://other.example/post/1',
  ])('rejects a link outside the supported source paths: %s', (value) =>
    expect(ticketSourcePath(value, 'home', origin)).toBeNull(),
  )
})
