import { fireEvent, render, screen } from '@testing-library/react'
import type { PropsWithChildren } from 'react'

import Timeline from '..'
import { weekStart, DAY, barBounds, WIDTH, type TTimelineRow, type TDependency } from '../geometry'

const mocks = vi.hoisted(() => ({ usePage: vi.fn() }))
vi.mock('../useTimelinePage', () => ({ default: mocks.usePage }))
vi.mock('~/ui/CommunityPreviewLink', () => ({
  default: ({ href, children }: PropsWithChildren<{ href: string }>) => (
    <a href={href}>{children}</a>
  ),
}))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/hooks/useTwBelt', () => ({
  default: () => ({
    cn: (...args: unknown[]) => args.filter(Boolean).join(' '),
    br: () => '',
    fg: () => '',
    bg: () => '',
  }),
}))

const start = weekStart(Date.now()) - 7 * DAY
const row = (id: string, day: number): TTimelineRow => ({
  id,
  title: 'Ticket ' + id,
  status: 'TODO',
  plannedStartAt: new Date(start + day * DAY).toISOString(),
  plannedEndAt: new Date(start + (day + 2) * DAY).toISOString(),
})
const edge: TDependency = {
  predecessorId: '1',
  successorId: '2',
  predecessorEndpoint: 'FINISH',
  successorEndpoint: 'START',
  predecessorTitle: 'Ticket 1',
  successorTitle: 'Ticket 2',
  waiting: true,
}

it('preserves the arrow after early start and keeps unscheduled issues and window controls accessible', () => {
  let waiting = true
  mocks.usePage.mockImplementation((_slug, _start, unscheduled) => ({
    data: {
      pages: [
        {
          entries: unscheduled
            ? [{ ...row('3', 0), plannedStartAt: null }]
            : [row('1', 0), row('2', 4)],
          dependencies: unscheduled ? [] : [{ ...edge, waiting }],
        },
      ],
    },
    isSuccess: true,
  }))
  const ui = render(<Timeline filter={{}} />)
  const bar = screen.getByRole('button', { name: 'Ticket 2 · ticket.board.wait_start' })
  fireEvent.click(bar)
  expect(bar.querySelectorAll('span')).toHaveLength(1)
  expect(screen.getByRole('link', { name: '#3 Ticket 3' })).toHaveAttribute(
    'href',
    '/home/ticket/3',
  )
  expect(screen.getByRole('link', { name: '#2 Ticket 2' })).toHaveAttribute(
    'href',
    '/home/ticket/2',
  )
  expect(ui.container.querySelectorAll('path[style*="marker-end"]')).toHaveLength(1)
  waiting = false
  ui.rerender(<Timeline filter={{}} />)
  expect(screen.getByRole('button', { name: /^Ticket 2$/ }).querySelectorAll('span')).toHaveLength(
    0,
  )
  expect(ui.container.querySelectorAll('path[style*="marker-end"]')).toHaveLength(1)
  fireEvent.click(screen.getByRole('button', { name: 'ticket.board.next' }))
  expect(mocks.usePage).toHaveBeenCalledWith('home', start + 7 * DAY, false, {})
})

it('clips a spanning bar at both boundaries and gives same-day work one day of width', () => {
  const spanning = { ...row('1', -10), plannedEndAt: new Date(start + 40 * DAY).toISOString() }
  expect(barBounds(spanning, start)).toEqual({ left: 0, right: WIDTH })
  const sameDay = row('2', 0)
  expect(barBounds({ ...sameDay, plannedEndAt: sameDay.plannedStartAt }, start)).toEqual({
    left: 0,
    right: 32,
  })
})

it('hides cached scheduled and backlog rows when refreshed access fails', () => {
  const refetch = vi.fn()
  const expired = {
    data: { pages: [{ entries: [row('9', 0)], dependencies: [edge] }] },
    isError: true,
    refetch,
  }
  mocks.usePage.mockReturnValue(expired)
  const ui = render(<Timeline filter={{}} />)
  expect(screen.queryByText(/Ticket 9/)).toBeNull()
  expect(ui.container.querySelector('path[style*="marker-end"]')).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: 'operation.failed_retry' }))
  expect(refetch).toHaveBeenCalledTimes(2)
})
