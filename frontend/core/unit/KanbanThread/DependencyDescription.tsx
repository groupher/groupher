import type { TimelineDependencyFieldsFragment } from '~/graphql/generated/graphql'
import useTrans from '~/hooks/useTrans'

/** Explains the two endpoints in ordinary language in the public board and internal workbench. */
export default function DependencyDescription({
  edge,
}: {
  edge: TimelineDependencyFieldsFragment
}) {
  const { t } = useTrans()
  const { predecessorTitle, successorTitle, predecessorEndpoint, successorEndpoint } = edge
  const key =
    predecessorEndpoint === 'START'
      ? successorEndpoint === 'START'
        ? 'ticket.board.after_ss'
        : 'ticket.board.after_sf'
      : successorEndpoint === 'START'
        ? 'ticket.board.after_fs'
        : 'ticket.board.after_ff'
  return <span>{t(key, { predecessor: predecessorTitle, successor: successorTitle })}</span>
}
