import { fireEvent, render, screen, waitFor } from '@testing-library/react'

import { KANBAN_BOARD } from '~/const/thread'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'
import useDsbShell from '~/stores/dsbShell/hooks'

import useKanban from '../../../logic/useKanban'
import Boards from '../Boards'

vi.mock('~/hooks/useTrans', () => ({
  default: () => ({
    t: (key: string) =>
      (
        {
          'article.status.backlog': 'Backlog',
          'article.status.todo': 'Todo',
          'article.status.wip': 'In progress',
          'article.status.done': 'Done',
        } as Record<string, string>
      )[key] || key,
  }),
}))

vi.mock('~/hooks/useDsbTab', () => ({
  default: () => ({ subTab: 'basic' }),
}))

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))

vi.mock('~/stores/account/hooks', () => ({
  default: () => ({ accountScope: null }),
}))

function Probe() {
  const { kanbanBoards, original } = useDsbShell()
  const { isKanbanBoardsTouched } = useKanban()

  return (
    <pre data-testid='probe'>
      {JSON.stringify({
        kanbanBoards,
        original: original.kanbanBoards,
        isKanbanBoardsTouched,
      })}
    </pre>
  )
}

describe('<Boards /> integration', () => {
  it.each(['toggle', 'cancel'])('restores the original board list with %s', async (action) => {
    const wrapper = makeStoreWrapper({
      dashboard: {
        kanbanBoards: [KANBAN_BOARD.TODO, KANBAN_BOARD.WIP, KANBAN_BOARD.DONE],
      },
      dsbEdit: true,
    })

    render(
      <>
        <Boards />
        <Probe />
      </>,
      { wrapper },
    )

    const boards = screen
      .getAllByRole('button')
      .filter((button) => button.hasAttribute('aria-pressed'))
    expect(boards).toHaveLength(3)
    for (const board of boards) expect(board).toHaveAttribute('aria-pressed', 'true')
    expect(screen.queryByText('dsb.saving_bar.save')).not.toBeInTheDocument()
    expect(screen.getByTestId('probe')).toHaveTextContent('"isKanbanBoardsTouched":false')

    const todo = screen.getByRole('button', { name: /Todo/i })
    fireEvent.click(todo)

    await waitFor(() => {
      expect(todo).toHaveAttribute('aria-pressed', 'false')
      expect(screen.getByTestId('probe')).toHaveTextContent('"kanbanBoards":["WIP","DONE"]')
      expect(screen.getByTestId('probe')).toHaveTextContent('"isKanbanBoardsTouched":true')
      expect(screen.getByText('dsb.saving_bar.save')).toBeInTheDocument()
      expect(screen.getByText('dsb.saving_bar.cancel')).toBeInTheDocument()
    })

    fireEvent.click(action === 'toggle' ? todo : screen.getByText('dsb.saving_bar.cancel'))

    await waitFor(() => {
      expect(todo).toHaveAttribute('aria-pressed', 'true')
      expect(screen.getByTestId('probe')).toHaveTextContent('"kanbanBoards":["TODO","WIP","DONE"]')
      expect(screen.getByTestId('probe')).toHaveTextContent('"isKanbanBoardsTouched":false')
    })
  })
})
