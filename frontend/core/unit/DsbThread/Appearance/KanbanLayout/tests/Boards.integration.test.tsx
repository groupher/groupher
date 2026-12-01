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
  it('shows saving bar after kanban boards change', async () => {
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

    expect(screen.queryByText('dsb.saving_bar.save')).not.toBeInTheDocument()
    expect(screen.getByTestId('probe')).toHaveTextContent('"isKanbanBoardsTouched":false')

    fireEvent.click(screen.getByRole('button', { name: /Todo/i }))

    await waitFor(() => {
      expect(screen.getByTestId('probe')).toHaveTextContent('"kanbanBoards":["WIP","DONE"]')
      expect(screen.getByTestId('probe')).toHaveTextContent('"isKanbanBoardsTouched":true')
      expect(screen.getByText('dsb.saving_bar.save')).toBeInTheDocument()
      expect(screen.getByText('dsb.saving_bar.cancel')).toBeInTheDocument()
    })
  })

  it('clears touched state after toggling a board off and back on', async () => {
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

    fireEvent.click(screen.getByRole('button', { name: /Todo/i }))

    await waitFor(() => {
      expect(screen.getByTestId('probe')).toHaveTextContent('"kanbanBoards":["WIP","DONE"]')
      expect(screen.getByTestId('probe')).toHaveTextContent('"isKanbanBoardsTouched":true')
    })

    fireEvent.click(screen.getByRole('button', { name: /Todo/i }))

    await waitFor(() => {
      expect(screen.getByTestId('probe')).toHaveTextContent('"kanbanBoards":["TODO","WIP","DONE"]')
      expect(screen.getByTestId('probe')).toHaveTextContent('"isKanbanBoardsTouched":false')
    })
  })
})
