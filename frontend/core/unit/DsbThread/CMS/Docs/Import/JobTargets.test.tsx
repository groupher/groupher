import { fireEvent, render, screen } from '@testing-library/react'
import type { ComponentProps } from 'react'
import { expect, it, vi } from 'vitest'

import { decodeJob } from './job'
import JobTargets from './JobTargets'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/ui/Buttons/Button', () => ({ default: 'button' }))
vi.mock('./salon/job_targets', () => ({ default: () => ({}) }))
vi.mock('~/query/mutation/optimistic/execute', () => ({
  createCommandHandle: () => ({ commandId: 'new-id' }),
}))

const props: ComponentProps<typeof JobTargets> = {
  targets: [],
  plan: null,
  collectionId: 'existing',
  sources: [
    { sourceCollectionKey: 'a', title: 'Desktop', slug: 'desktop' },
    { sourceCollectionKey: 'b', title: 'Cloud', slug: 'cloud' },
  ],
  collections: [{ id: 'existing', title: 'Guide' }],
  busy: false,
  onSave: vi.fn(),
}

const save = () => screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.save' })

it('maps two sources to one destination and omits skipped sources', () => {
  render(<JobTargets {...props} />)
  expect(save()).toBeDisabled()
  fireEvent.change(screen.getByLabelText('Desktop'), { target: { value: 'existing' } })
  fireEvent.change(screen.getByLabelText('Cloud'), { target: { value: 'existing' } })
  fireEvent.click(save())
  expect(props.onSave).toHaveBeenCalledWith(
    [{ targetKey: 'existing', existingCollectionId: 'existing', sourceCollectionKeys: ['a', 'b'] }],
    [],
  )
  fireEvent.change(screen.getByLabelText('Cloud'), { target: { value: '' } })
  fireEvent.click(save())
  expect(props.onSave).toHaveBeenLastCalledWith(
    [{ targetKey: 'existing', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] }],
    [],
  )
})

it('saves only stable decisions and hides stale changes after remapping', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  render(
    <JobTargets
      {...props}
      targets={targets}
      plan={{
        units: [],
        decisions: [],
        operations: [
          {
            targetKey: 'guide',
            sourceCollectionKey: 'a',
            nodeKey: 'intro',
            contentKey: 'content',
            operation: 'conflict',
            decision: null,
            navigationDecision: 'update',
            contentDecision: 'conflict',
            comparison: {
              body: { base: 'a', source: 'b', local: 'a' },
              navigation: { base: 'a', source: 'a', local: 'a' },
              assets: { base: null, source: 'b', local: null },
            },
          },
        ],
        conflicts: [{ targetKey: 'guide', contentKey: 'content', code: 'sharedAudience' }],
      }}
    />,
  )
  expect(screen.getByRole('table')).toHaveTextContent('dsb.doc.bulk_import.job.version 2')
  expect(screen.getByRole('table')).toHaveTextContent('dsb.doc.bulk_import.job.absent')
  expect(screen.getByText('dsb.doc.bulk_import.review.shared_overwrite')).toBeInTheDocument()
  fireEvent.change(screen.getByLabelText('content'), { target: { value: 'useSource' } })
  fireEvent.click(save())
  expect(props.onSave).toHaveBeenCalledWith(targets, [
    { targetKey: 'guide', contentKey: 'content', action: 'useSource' },
  ])
  fireEvent.change(screen.getByLabelText('Cloud'), { target: { value: 'existing' } })
  expect(screen.queryByLabelText('content')).toBeNull()
  fireEvent.click(save())
  expect(props.onSave).toHaveBeenLastCalledWith(
    [{ ...targets[0], sourceCollectionKeys: ['a', 'b'] }],
    [],
  )
})

it('requires explicit confirmation and clears it when the target changes', () => {
  const onConfirm = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={[
        { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
      ]}
      plan={{
        units: [{ unitId: 'unit', targetKeys: ['guide'] }],
        operations: [],
        decisions: [],
        conflicts: [],
      }}
      onConfirm={onConfirm}
    />,
  )
  const confirm = () => screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.confirm' })
  expect(confirm()).toBeDisabled()
  fireEvent.click(screen.getByRole('checkbox'))
  fireEvent.click(confirm())
  expect(onConfirm).toHaveBeenCalledOnce()
  fireEvent.change(screen.getByLabelText('Cloud'), { target: { value: 'existing' } })
  expect(screen.queryByRole('checkbox')).toBeNull()
  fireEvent.change(screen.getByLabelText('Cloud'), { target: { value: '' } })
  expect(confirm()).toBeDisabled()
})

it('only offers a single skip per affected target and content, keeping global errors blocking', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const page = {
    targetKey: 'guide',
    contentKey: 'body',
    sourceCollectionKey: 'a',
    nodeKey: 'intro',
    resolution: 'skip' as const,
    path: 'docs/intro.md',
  }
  const onSave = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      onConfirm={vi.fn()}
      plan={{
        units: [],
        operations: [],
        decisions: [],
        conflicts: [
          { ...page, code: 'unresolved_link' },
          { ...page, code: 'unresolved_asset', nodeKey: 'second' },
          { targetKey: null, contentKey: null, code: 'ambiguous_route', resolution: 'fixSource' },
        ],
      }}
    />,
  )
  expect(screen.getAllByText('docs/intro.md')).toHaveLength(2)
  expect(screen.getByText('dsb.doc.bulk_import.job.fixSource')).toBeInTheDocument()
  const choice = screen.getByLabelText('body') as HTMLSelectElement
  expect(Array.from(choice.options, (option) => option.value)).toEqual(['', 'skip'])
  fireEvent.change(choice, { target: { value: 'skip' } })
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
  expect(onSave).toHaveBeenCalledWith(targets, [
    { targetKey: 'guide', contentKey: 'body', action: 'skip' },
  ])
  expect(screen.queryByRole('checkbox')).toBeNull()
})

it.each(['share', 'independentCopy'] as const)(
  'B package applies %s only to the two setup pages',
  (action) => {
    const targets = ['desktop', 'cloud'].map((key) => ({
      targetKey: key,
      existingCollectionId: key,
      sourceCollectionKeys: [key],
    }))
    const operations = targets.flatMap(({ targetKey }) =>
      ['intro', 'setup'].map((nodeKey) => ({
        targetKey,
        sourceCollectionKey: targetKey,
        nodeKey,
        nodeType: 'page',
        contentKey: nodeKey === 'intro' ? targetKey + '-intro' : 'setup',
        operation: 'create',
        decision: null,
        contentDecision: 'create',
        navigationDecision: 'create',
      })),
    )
    const onSave = vi.fn()
    const onConfirm = vi.fn()
    const input = {
      ...props,
      targets,
      onSave,
      onConfirm,
      collections: [
        { id: 'desktop', title: 'Desktop' },
        { id: 'cloud', title: 'Cloud' },
      ],
      sources: targets.map(({ targetKey }) => ({
        sourceCollectionKey: targetKey,
        title: targetKey,
        slug: targetKey,
      })),
    }
    const conflicts = operations
      .filter((row) => row.contentKey === 'setup')
      .map((row) => ({ ...row, code: 'sharedIdentity' }))
    const plan = {
      operations,
      conflicts,
      decisions: [],
      units: [
        {
          unitId: 'joint',
          targetKeys: ['desktop', 'cloud'],
          dependencies: [
            {
              dependencyType: 'content' as const,
              fromTargetKey: 'cloud',
              toTargetKey: 'desktop',
              key: 'setup',
            },
          ],
        },
      ],
    }
    const { rerender } = render(<JobTargets {...input} plan={plan} />)
    expect(screen.getByText(/dsb.doc.bulk_import.job.selectedCount 4/)).toBeInTheDocument()
    expect(screen.getByText(/dsb.doc.bulk_import.job.overwriteCount 0/)).toBeInTheDocument()
    expect(screen.getByText(/dsb.doc.bulk_import.job.jointCommit/)).toBeInTheDocument()
    expect(screen.getByText(/dsb.doc.bulk_import.job.contentDependency/)).toHaveTextContent(
      'Cloud → Desktop',
    )
    const choice = screen.getByLabelText('dsb.doc.bulk_import.job.sharing setup')
    expect(screen.getAllByText(/dsb.doc.bulk_import.job.sharing /)).toHaveLength(1)
    expect(screen.getByText('desktop / setup → Desktop')).toBeInTheDocument()
    expect(screen.getByText('cloud / setup → Cloud')).toBeInTheDocument()
    expect(screen.queryByRole('checkbox')).toBeNull()
    fireEvent.change(choice, { target: { value: action } })
    fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
    const decisions = targets.map(({ targetKey }) => ({ targetKey, contentKey: 'setup', action }))
    expect(onSave).toHaveBeenCalledWith(targets, decisions)
    expect(screen.queryByRole('checkbox')).toBeNull()
    rerender(<JobTargets key='next' {...input} plan={{ ...plan, decisions, conflicts: [] }} />)
    expect(screen.getByRole('checkbox')).toBeInTheDocument()
    expect(screen.getByLabelText('dsb.doc.bulk_import.job.sharing setup')).toHaveValue(action)
  },
)

it('shows the normalized sibling order only under the affected B package parent', () => {
  const targets = ['desktop', 'cloud'].map((key) => ({
    targetKey: key,
    existingCollectionId: key,
    sourceCollectionKeys: [key],
  }))
  const parent = {
    targetKey: 'desktop',
    sourceCollectionKey: 'desktop',
    nodeKey: 'start',
    contentKey: null,
    operation: 'create',
    decision: null,
    contentDecision: null,
    navigationDecision: 'create',
    orderNormalized: true,
  }
  const child = (nodeKey: string, index: number) => ({
    ...parent,
    nodeKey,
    index,
    parentKey: 'start',
    orderNormalized: false,
  })
  const other = { targetKey: 'cloud', sourceCollectionKey: 'cloud', orderNormalized: false }
  render(
    <JobTargets
      {...props}
      targets={targets}
      plan={{
        units: [],
        decisions: [],
        conflicts: [],
        operations: [
          parent,
          child('intro', 1),
          child('more', 0),
          child('shortcut', 2),
          { ...parent, ...other },
          { ...child('intro', 0), ...other },
          { ...child('old', 3), operation: 'removalCandidate' },
        ],
      }}
    />,
  )
  expect(screen.getByRole('status')).toHaveTextContent(
    'dsb.doc.bulk_import.job.orderNormalized more → intro → shortcut',
  )
})

it('shows the skipped pin beside each affected B package intro, excluding setup', () => {
  const targets = ['desktop', 'cloud'].map((key) => ({
    targetKey: key,
    existingCollectionId: key,
    sourceCollectionKeys: [key],
  }))
  const operations = targets.flatMap(({ targetKey }) => {
    const intro = {
      targetKey,
      sourceCollectionKey: targetKey,
      nodeKey: 'intro',
      contentKey: targetKey + '-intro',
      operation: 'skip',
      decision: 'skip',
      navigationDecision: 'skip',
      contentDecision: 'skip',
      pinSkipped: true,
    }
    return [
      intro,
      {
        ...intro,
        nodeKey: 'setup',
        contentKey: 'setup',
        operation: 'create',
        decision: 'share',
        pinSkipped: false,
      },
    ]
  })
  render(
    <JobTargets
      {...props}
      targets={targets}
      plan={{ units: [], decisions: [], conflicts: [], operations }}
    />,
  )
  const notices = screen.getAllByText('dsb.doc.bulk_import.job.pinSkipped')
  expect(notices).toHaveLength(2)
  expect(notices[0].parentElement).toHaveTextContent('desktop / intro')
  expect(notices[1].parentElement).toHaveTextContent('cloud / intro')
})

it('shows excluded files and warning locations without exposing source messages or raw URLs', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const plan = {
    units: [],
    operations: [],
    decisions: [],
    conflicts: [],
    warnings: [
      { code: 'excluded_source', reason: 'unlisted', path: 'drafts/old.md' },
      {
        code: 'unsupported_component',
        path: 'docs/intro.mdx',
        targetKey: 'guide',
        sourceCollectionKey: 'a',
        nodeKey: 'intro',
        message: 'https://private.example/?token=secret',
      },
      { code: 'excluded_source', reason: 'hidden', path: 'hidden.md' },
      { code: 'excluded_source', reason: 'unknown', path: 'other.md' },
      { code: 'unsupported_attribute' },
      { code: 'draft_page', path: 'https://private.example/?token=secret' },
    ],
  }
  render(<JobTargets {...props} targets={targets} plan={plan} onConfirm={vi.fn()} />)
  expect(screen.getByText('dsb.doc.bulk_import.job.excluded_hidden')).toBeInTheDocument()
  expect(screen.getAllByText('dsb.doc.bulk_import.job.excluded_source')).toHaveLength(3)
  expect(screen.getByText('dsb.doc.bulk_import.job.excluded_unlisted')).toBeInTheDocument()
  expect(screen.getByText('dsb.doc.bulk_import.job.unsupported_attribute')).toBeInTheDocument()
  expect(screen.getByText('drafts/old.md')).toBeInTheDocument()
  expect(screen.getByText('docs/intro.mdx')).toBeInTheDocument()
  expect(screen.getByText(/a \/ intro/)).toBeInTheDocument()
  expect(document.body).not.toHaveTextContent(/private\.example|token=secret/)
  expect(screen.getByRole('checkbox')).toBeInTheDocument()
})

it.each(['missing_icon_link', 'unsupported_icon_link'])('offers only skip for %s', (code) => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  render(
    <JobTargets
      {...props}
      targets={targets}
      plan={{
        units: [],
        operations: [],
        decisions: [],
        conflicts: [{ code, targetKey: 'guide', contentKey: 'body', resolution: 'skip' }],
      }}
    />,
  )
  expect(screen.getByText('dsb.doc.bulk_import.job.' + code)).toBeInTheDocument()
  const choice = screen.getByLabelText('body') as HTMLSelectElement
  expect(Array.from(choice.options, (option) => option.value)).toEqual(['', 'skip'])
})

it('lets a reviewer undo a saved skip and recalculate a blocked plan without losing other decisions', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const decisions = [
    { targetKey: 'guide', contentKey: 'docs/target.md', action: 'skip' as const },
    { targetKey: 'guide', contentKey: 'docs/intro.md', action: 'independentCopy' as const },
  ]
  const onSave = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      onConfirm={vi.fn()}
      plan={{
        units: [],
        operations: [],
        decisions,
        conflicts: ['a', 'b', 'c'].map((nodeKey) => ({
          code: 'unresolvedReference',
          targetKey: 'guide',
          contentKey: nodeKey,
          nodeKey,
          reference: {
            sourceCollectionKey: 'a',
            nodeKey: 'target',
            contentKey: 'https://private.example/?token=secret',
          },
        })),
      }}
    />,
  )
  expect(screen.getAllByText(/dsb.doc.bulk_import.job.reference a \/ target/)).toHaveLength(3)
  expect(document.body).not.toHaveTextContent('private.example')
  fireEvent.click(
    screen.getByRole('button', { name: /dsb.doc.bulk_import.job.undoSkip.*docs\/target.md/ }),
  )
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
  expect(onSave).toHaveBeenCalledExactlyOnceWith(targets, [decisions[1]])
  expect(screen.queryByRole('checkbox')).toBeNull()
})

it('allows a retained local decision to be changed even without a conflict', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const onSave = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      plan={{
        units: [],
        decisions: [],
        conflicts: [],
        operations: [
          {
            targetKey: 'guide',
            sourceCollectionKey: 'a',
            nodeKey: 'intro',
            contentKey: 'body',
            operation: 'keepLocal',
            decision: null,
            contentDecision: 'keepLocal',
            navigationDecision: 'skip',
            retained: { contentDecision: 'keepLocal', navigationDecision: 'skip' },
          },
        ],
      }}
    />,
  )
  const choice = screen.getByLabelText('dsb.doc.bulk_import.job.retained body')
  fireEvent.change(choice, { target: { value: 'useSource' } })
  fireEvent.click(save())
  expect(onSave).toHaveBeenCalledWith(targets, [
    { targetKey: 'guide', contentKey: 'body', action: 'useSource' },
  ])
})

it('does not infer an existing mapping from the same GitHub path or title', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const operation = {
    targetKey: 'guide',
    sourceCollectionKey: 'a',
    nodeKey: 'docs/index.md',
    contentKey: 'docs/index.md',
    nodeType: 'page',
    operation: 'conflict',
    decision: null,
    contentDecision: null,
    navigationDecision: null,
  }
  const onSave = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      onConfirm={vi.fn()}
      plan={{
        units: [],
        operations: [operation],
        decisions: [],
        conflicts: [{ ...operation, code: 'unresolvedIdentity' }],
      }}
    />,
  )
  const choice = screen.getByLabelText('docs/index.md')
  expect(choice).toHaveValue('')
  expect(screen.queryByRole('checkbox')).toBeNull()
  expect(save()).toBeDisabled()
  expect(onSave).not.toHaveBeenCalled()
})

it('confirms only explicitly selected authorized mappings before offering overwrite decisions', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const operations = ['intro', 'reference'].map((nodeKey) => ({
    targetKey: 'guide',
    sourceCollectionKey: 'a',
    nodeKey,
    contentKey: nodeKey,
    nodeType: 'page',
    operation: 'conflict',
    decision: null,
    contentDecision: null,
    navigationDecision: null,
    mappingConfirmation: true,
  }))
  const plan = {
    units: [],
    operations,
    decisions: [],
    conflicts: operations.map((row) => ({ ...row, code: 'unresolvedIdentity' })),
  }
  const onSave = vi.fn()
  render(<JobTargets {...props} targets={targets} plan={plan} onSave={onSave} />)
  const options = screen.getAllByRole('checkbox')
  expect(options).toHaveLength(2)
  expect(options[0]).not.toBeChecked()
  expect(options[1]).not.toBeChecked()
  expect(screen.queryByText('dsb.doc.bulk_import.job.useSource')).toBeNull()
  fireEvent.click(options[0])
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
  expect(onSave).toHaveBeenCalledExactlyOnceWith(targets, [
    { targetKey: 'guide', contentKey: 'intro', action: 'confirmMapping' },
  ])
})

it('requires a separate decision for a confirmed mapping with divergent changes', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const row = {
    targetKey: 'guide',
    sourceCollectionKey: 'a',
    nodeKey: 'intro',
    contentKey: 'body',
    nodeType: 'page',
    operation: 'conflict',
    decision: 'confirmMapping',
    contentDecision: 'conflict',
    navigationDecision: 'skip',
    mappingConfirmation: true,
  }
  const plan = {
    units: [],
    operations: [row],
    conflicts: [{ ...row, code: 'divergentChanges' }],
    decisions: [{ targetKey: 'guide', contentKey: 'body', action: 'confirmMapping' as const }],
  }
  const onSave = vi.fn()
  render(
    <JobTargets {...props} targets={targets} plan={plan} onSave={onSave} onConfirm={vi.fn()} />,
  )
  const choice = screen.getByLabelText('body') as HTMLSelectElement
  expect(Array.from(choice.options, (option) => option.value)).toEqual([
    '',
    'confirmMappingKeepLocal',
    'confirmMappingUseSource',
    'skip',
  ])
  fireEvent.change(choice, { target: { value: 'confirmMappingKeepLocal' } })
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
  expect(onSave).toHaveBeenCalledWith(targets, [
    { targetKey: 'guide', contentKey: 'body', action: 'confirmMappingKeepLocal' },
  ])
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.undoMapping body' }))
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
  expect(onSave).toHaveBeenLastCalledWith(targets, [])
})

it.each([
  { shared: false, action: 'useSource', conflict: false },
  { shared: false, action: 'confirmMappingUseSource', conflict: false },
  { shared: true, action: 'useSource', conflict: false },
  { shared: true, action: 'confirmMappingUseSource', conflict: false },
  { shared: true, action: null, conflict: true },
  { shared: false, action: null, conflict: true },
] as const)(
  'shows overwrite impact only for shared operations ($shared, $action)',
  ({ shared, action, conflict }) => {
    const identity = { targetKey: 'guide', contentKey: 'body' }
    render(
      <JobTargets
        {...props}
        targets={[
          { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
        ]}
        plan={{
          units: [],
          decisions: action ? [{ ...identity, action }] : [],
          conflicts: conflict ? [{ ...identity, code: 'divergentChanges' }] : [],
          operations: [
            {
              ...identity,
              shared,
              nodeType: 'page',
              sourceCollectionKey: 'a',
              nodeKey: 'intro',
              operation: conflict ? 'conflict' : 'update',
              decision: action,
              contentDecision: conflict ? 'conflict' : 'update',
              navigationDecision: 'skip',
            },
          ],
        }}
      />,
    )
    expect(screen.queryAllByText('dsb.doc.bulk_import.job.shared')).toHaveLength(shared ? 1 : 0)
  },
)

it('resolves navigation conflicts separately for matching node keys in merged sources', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a', 'b'] },
  ]
  const tab = { targetKey: 'guide', sourceCollectionKey: 'a', nodeKey: 'start' }
  const group = { ...tab, sourceCollectionKey: 'b' }
  const onSave = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      plan={{
        units: [],
        operations: [],
        decisions: [],
        conflicts: [tab, group].map((id) => ({
          ...id,
          contentKey: null,
          code: 'divergentChanges',
        })),
      }}
    />,
  )
  expect(screen.queryByText('dsb.doc.bulk_import.job.fixSource')).toBeNull()
  fireEvent.change(screen.getByLabelText('dsb.doc.bulk_import.job.navigation a / start'), {
    target: { value: 'keepLocal' },
  })
  fireEvent.change(screen.getByLabelText('dsb.doc.bulk_import.job.navigation b / start'), {
    target: { value: 'useSource' },
  })
  fireEvent.click(save())
  expect(onSave).toHaveBeenCalledWith(targets, [
    { ...tab, action: 'keepLocal' },
    { ...group, action: 'useSource' },
  ])
  fireEvent.change(screen.getByLabelText('dsb.doc.bulk_import.job.navigation a / start'), {
    target: { value: '' },
  })
  fireEvent.click(save())
  expect(onSave).toHaveBeenLastCalledWith(targets, [{ ...group, action: 'useSource' }])
})

it('allows a saved navigation decision to be withdrawn after recomputation', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const onSave = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      plan={{
        units: [],
        operations: [],
        conflicts: [],
        decisions: [
          { targetKey: 'guide', sourceCollectionKey: 'a', nodeKey: 'group', action: 'keepLocal' },
        ],
      }}
    />,
  )
  const choice = screen.getByLabelText('dsb.doc.bulk_import.job.navigation a / group')
  expect(choice).toHaveValue('keepLocal')
  fireEvent.change(choice, { target: { value: '' } })
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
  expect(onSave).toHaveBeenCalledWith(targets, [])
})

it.each([
  ['keepLocal', 'useSource'],
  ['useSource', 'keepLocal'],
] as const)('keeps Page body %s independent from navigation %s', (body, navigation) => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const id = { targetKey: 'guide', sourceCollectionKey: 'a', nodeKey: 'intro' }
  const row = {
    ...id,
    contentKey: 'body',
    nodeType: 'page',
    contentDecision: 'conflict',
    navigationDecision: 'conflict',
    operation: 'conflict',
    decision: null,
  }
  const onSave = vi.fn()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      plan={{
        units: [],
        operations: [row],
        decisions: [],
        conflicts: [{ ...row, code: 'divergentChanges' }],
      }}
    />,
  )
  const bodyChoice = screen.getByLabelText('dsb.doc.bulk_import.job.body body')
  const navChoice = screen.getByLabelText('dsb.doc.bulk_import.job.navigation a / intro')
  fireEvent.change(bodyChoice, { target: { value: body } })
  fireEvent.change(navChoice, { target: { value: navigation } })
  fireEvent.click(save())
  const content = { targetKey: 'guide', contentKey: 'body', action: body }
  expect(onSave).toHaveBeenCalledWith(targets, [content, { ...id, action: navigation }])
  fireEvent.change(navChoice, { target: { value: '' } })
  fireEvent.click(save())
  expect(onSave).toHaveBeenLastCalledWith(targets, [content])
})

it('offers only the affected Page dimension and keeps retained navigation independently editable', () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
  ]
  const id = { targetKey: 'guide', sourceCollectionKey: 'a', nodeKey: 'intro' }
  const row = {
    ...id,
    contentKey: 'body',
    nodeType: 'page',
    contentDecision: 'skip',
    navigationDecision: 'conflict',
    operation: 'conflict',
    decision: null,
  }
  const onSave = vi.fn()
  const view = render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      plan={{
        units: [],
        operations: [row],
        decisions: [],
        conflicts: [{ ...row, code: 'retainedChanged' }],
      }}
    />,
  )
  expect(screen.queryByLabelText('body')).toBeNull()
  expect(screen.getByLabelText('dsb.doc.bulk_import.job.navigation a / intro')).toBeInTheDocument()
  view.unmount()
  render(
    <JobTargets
      {...props}
      targets={targets}
      onSave={onSave}
      plan={{
        units: [],
        operations: [
          {
            ...row,
            operation: 'keepLocal',
            navigationDecision: 'keepLocal',
            retained: { contentDecision: null, navigationDecision: 'keepLocal' },
          },
        ],
        decisions: [],
        conflicts: [],
      }}
    />,
  )
  fireEvent.change(screen.getByLabelText(/retained.*navigation a \/ intro/), {
    target: { value: 'useSource' },
  })
  fireEvent.click(save())
  expect(onSave).toHaveBeenCalledWith(targets, [{ ...id, action: 'useSource' }])
})

it.each([true, false])(
  'clears navigation on skip and leaves it undecided on undo (navigation first: %s)',
  (navigationFirst) => {
    const targets = [
      { targetKey: 'guide', existingCollectionId: 'existing', sourceCollectionKeys: ['a'] },
    ]
    const id = { targetKey: 'guide', sourceCollectionKey: 'a', nodeKey: 'intro' }
    const row = {
      ...id,
      contentKey: 'body',
      nodeType: 'page',
      contentDecision: 'conflict',
      navigationDecision: 'conflict',
      operation: 'conflict',
      decision: null,
    }
    const job = decodeJob({
      jobId: 'job',
      status: 'reviewing',
      expiresAt: '2030-01-01T00:00:00Z',
      planRevision: 1,
      retryable: false,
      actions: ['selectTargets'],
      progress: {},
      targets,
      sourceCollections: props.sources,
      plan: {
        units: [],
        operations: [row],
        decisions: [],
        conflicts: ['content', 'navigation'].map((dimension) => ({
          ...id,
          contentKey: 'body',
          code: 'divergentChanges',
          dimension,
        })),
      },
    })
    expect(job.plan?.conflicts.map((issue) => issue.dimension)).toEqual(['content', 'navigation'])
    const onSave = vi.fn()
    render(<JobTargets {...props} targets={targets} plan={job.plan} onSave={onSave} />)
    expect(screen.getByText('dsb.doc.bulk_import.job.body ·')).toBeInTheDocument()
    expect(screen.getByText('dsb.doc.bulk_import.job.navigation ·')).toBeInTheDocument()
    const body = screen.getByLabelText('dsb.doc.bulk_import.job.body body')
    const nav = screen.getByLabelText('dsb.doc.bulk_import.job.navigation a / intro')
    if (navigationFirst) fireEvent.change(nav, { target: { value: 'keepLocal' } })
    fireEvent.change(body, { target: { value: 'skip' } })
    expect(nav).toBeDisabled()
    expect(nav).toHaveValue('')
    fireEvent.change(nav, { target: { value: 'useSource' } })
    fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.recompute' }))
    expect(onSave).toHaveBeenCalledWith(targets, [
      { targetKey: 'guide', contentKey: 'body', action: 'skip' },
    ])
    fireEvent.change(body, { target: { value: '' } })
    expect(nav).toBeEnabled()
    expect(nav).toHaveValue('')
    fireEvent.change(nav, { target: { value: 'useSource' } })
    fireEvent.click(save())
    expect(onSave).toHaveBeenLastCalledWith(targets, [{ ...id, action: 'useSource' }])
  },
)
