import { useQuery } from '@tanstack/react-query'
import { useDeferredValue, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type { TicketEndpoint } from '~/graphql/generated/graphql'
import useTrans from '~/hooks/useTrans'
import { executeCommand } from '~/query/mutation/optimistic/execute'
import { setTicketDependency, ticketDependencyList, ticketSearch } from '~/schemas/pages/ticket'
import type { TTicket } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import DependencyDescription from '~/unit/KanbanThread/DependencyDescription'

import useSalon from './salon/dependencies'

type TProps = {
  ticket: TTicket
  pending: boolean
  run: (action: () => Promise<unknown>, success: string) => Promise<boolean>
}

export default function TicketDependencies({ ticket, pending, run }: TProps) {
  const { accountScope } = useAccount()
  const { slug } = useCommunity()
  const { t } = useTrans()
  const s = useSalon()
  const [term, setTerm] = useState('')
  const query = useDeferredValue(term.trim())
  const [chosen, setChosen] = useState('')
  const [preceding, setPreceding] = useState<TicketEndpoint>('FINISH')
  const [following, setFollowing] = useState<TicketEndpoint>('START')
  const edges = useQuery({
    queryKey: ['ticket', 'dependencies', slug, ticket.id, accountScope],
    queryFn: async ({ signal }) =>
      (
        await browserGraphQLRequest(
          ticketDependencyList,
          { community: slug, id: ticket.id },
          { signal, accountScope: accountScope ?? undefined },
        )
      ).ticketDependenciesInternal,
    enabled: !!accountScope,
  })
  const search = useQuery({
    queryKey: ['ticket', 'dependency-search', slug, query, accountScope],
    queryFn: async ({ signal }) =>
      (
        await browserGraphQLRequest(
          ticketSearch,
          { community: slug, query },
          { signal, accountScope: accountScope ?? undefined },
        )
      ).ticketSearch,
    enabled: !!accountScope && Boolean(query),
  })
  const candidates = (search.data?.entries ?? []).filter((item) => item.id !== ticket.id)
  const endpointLabel = (value: TicketEndpoint) =>
    t(value === 'START' ? 'ticket.board.start' : 'ticket.board.finish')
  const options = (['START', 'FINISH'] as const).map((v) => (
    <option key={v} value={v}>
      {endpointLabel(v)}
    </option>
  ))
  const change = (
    predecessorId: string,
    predecessorEndpoint: TicketEndpoint,
    successorEndpoint: TicketEndpoint,
    present: boolean,
  ) =>
    run(
      () =>
        executeCommand({
          request: (vars) => browserGraphQLRequest(setTicketDependency, vars),
          variables: {
            community: slug,
            id: ticket.id,
            predecessorId,
            predecessorEndpoint,
            successorEndpoint,
            expectedWorkflowVersion: ticket.workflowVersion!,
            present,
          },
        }),
      t('ticket.board.saved'),
    )
  return (
    <section className={s.panel}>
      <h2 className='font-semibold'>{t('ticket.board.dependencies')}</h2>
      {edges.isSuccess && !edges.data.length && (
        <p className={s.hint}>{t('ticket.board.empty_edges')}</p>
      )}
      {edges.isError && (
        <button type='button' onClick={() => edges.refetch()}>
          {t('ticket.board.edges_error')}
        </button>
      )}
      {edges.data?.map((edge) => (
        <div
          key={[
            edge.predecessorId,
            edge.predecessorEndpoint,
            edge.successorId,
            edge.successorEndpoint,
          ].join(':')}
          className={s.item}
        >
          <DependencyDescription edge={edge} />
          {edge.waiting && (
            <span>
              {t(
                edge.successorEndpoint === 'START'
                  ? 'ticket.board.wait_start'
                  : 'ticket.board.wait_finish',
              )}
            </span>
          )}
          {edge.successorId === ticket.id && (
            <button
              type='button'
              disabled={pending}
              className={s.control}
              onClick={() =>
                change(edge.predecessorId, edge.predecessorEndpoint, edge.successorEndpoint, false)
              }
            >
              {t('ticket.board.remove')}
            </button>
          )}
        </div>
      ))}
      <form
        className={s.form}
        onSubmit={async (event) => {
          event.preventDefault()
          if (chosen && (await change(chosen, preceding, following, true))) {
            setChosen('')
            setTerm('')
          }
        }}
      >
        <label className={s.label}>
          {t('ticket.board.predecessor')}
          <input
            className={s.control}
            placeholder={t('ticket.board.search')}
            value={term}
            onChange={(e) => {
              setTerm(e.target.value)
              setChosen('')
            }}
          />
        </label>
        <label className={s.label}>
          {t('ticket.board.matches')}
          <select className={s.control} value={chosen} onChange={(e) => setChosen(e.target.value)}>
            <option value=''>—</option>
            {candidates.map((item) => (
              <option value={item.id} key={item.id}>
                {item.title}
              </option>
            ))}
          </select>
        </label>
        <label className={s.label}>
          {t('ticket.board.when')}
          <select
            className={s.control}
            value={preceding}
            onChange={(e) => setPreceding(e.target.value as TicketEndpoint)}
          >
            {options}
          </select>
        </label>
        <label className={s.label}>
          {t('ticket.board.then')}
          <select
            className={s.control}
            value={following}
            onChange={(e) => setFollowing(e.target.value as TicketEndpoint)}
          >
            {options}
          </select>
        </label>
        <button
          type='submit'
          className={s.control}
          disabled={pending || !chosen || ticket.workflowVersion == null}
        >
          {t('ticket.board.add')}
        </button>
      </form>
    </section>
  )
}
