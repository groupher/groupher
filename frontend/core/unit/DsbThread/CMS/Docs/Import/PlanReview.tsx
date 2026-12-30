import useTrans from '~/hooks/useTrans'

import Comparison from './Comparison'
import Difference from './Difference'
import { safeDiagnostic } from './job'
import useSalon from './salon/job_targets'
import { sharedChoice, type sharedPages } from './sharing'
import { DECISIONS, type TImportDecision, type TImportPlan, type TReview } from './spec'

type Props = {
  review?: TReview
  plan: TImportPlan
  titles: Map<string, string>
  shared: ReturnType<typeof sharedPages>
  decisions: TImportDecision[]
  busy: boolean
  onChange: (items: TImportDecision[]) => void
}

const labels = {
  confirmMapping: 'dsb.doc.bulk_import.job.confirmMapping',
  confirmMappingKeepLocal: 'dsb.doc.bulk_import.job.keepLocal',
  confirmMappingUseSource: 'dsb.doc.bulk_import.job.useSource',
  keepLocal: 'dsb.doc.bulk_import.job.keepLocal',
  useSource: 'dsb.doc.bulk_import.job.useSource',
  skip: 'dsb.doc.bulk_import.job.skip_action',
  independentCopy: 'dsb.doc.bulk_import.job.independentCopy',
  share: 'dsb.doc.bulk_import.job.share',
} as const

type TranslationKey = Parameters<ReturnType<typeof useTrans>['t']>[0]

const exclusionReasons: Record<string, TranslationKey> = {
  hidden: 'dsb.doc.bulk_import.job.excluded_hidden',
  shared_fragment: 'dsb.doc.bulk_import.job.excluded_shared_fragment',
  other_language: 'dsb.doc.bulk_import.job.excluded_other_language',
  generated_api: 'dsb.doc.bulk_import.job.excluded_generated_api',
  component_page: 'dsb.doc.bulk_import.job.excluded_component_page',
  unlisted: 'dsb.doc.bulk_import.job.excluded_unlisted',
}

const diagnostics: Record<string, TranslationKey> = {
  unresolvedReference: 'dsb.doc.bulk_import.job.unresolvedReference',
  ambiguousReference: 'dsb.doc.bulk_import.job.ambiguousReference',
  missing_icon_link: 'dsb.doc.bulk_import.job.missing_icon_link',
  unsupported_icon_link: 'dsb.doc.bulk_import.job.unsupported_icon_link',
  unsupported_attribute: 'dsb.doc.bulk_import.job.unsupported_attribute',

  excluded_source: 'dsb.doc.bulk_import.job.excluded_source',
  draft_page: 'dsb.doc.bulk_import.job.draft_page',
  generated_api: 'dsb.doc.bulk_import.job.generated_api',
  unsupported_component: 'dsb.doc.bulk_import.job.unsupported_component',
  unsupported_dynamic_config: 'dsb.doc.bulk_import.job.unsupported_dynamic_config',
  unsupported_navigation: 'dsb.doc.bulk_import.job.unsupported_navigation',
  uncertain_navigation_order: 'dsb.doc.bulk_import.job.uncertain_navigation_order',

  unsupported_markdown: 'dsb.doc.bulk_import.job.unsupported_markdown',
  empty_document: 'dsb.doc.bulk_import.job.empty_document',
  unresolved_asset: 'dsb.doc.bulk_import.job.unresolved_asset',
  unresolved_link: 'dsb.doc.bulk_import.job.unresolved_link',
  invalid_anchor: 'dsb.doc.bulk_import.job.invalid_anchor',
  unsupported_image: 'dsb.doc.bulk_import.job.unsupported_image',
  ambiguous_route: 'dsb.doc.bulk_import.job.ambiguous_route',
  missing_navigation_target: 'dsb.doc.bulk_import.job.missing_navigation_target',
  duplicate_navigation: 'dsb.doc.bulk_import.job.duplicate_navigation',
  unsupported_navigation_link: 'dsb.doc.bulk_import.job.unsupported_navigation_link',
  unsupportedContent: 'dsb.doc.bulk_import.job.unsupportedContent',
}

export default function PlanReview({
  review,
  plan,
  shared,
  titles,
  decisions,
  busy,
  onChange,
}: Props) {
  const { t } = useTrans()
  const s = useSalon()

  function choose(targetKey: string, contentKey: string, value: string) {
    const action = DECISIONS.find((item) => item === value)
    const rest = decisions.filter((item) => {
      if (item.targetKey !== targetKey) return true
      if (item.contentKey === contentKey) return false
      return (
        action !== 'skip' ||
        !('sourceCollectionKey' in item) ||
        operations.get(navigationKey(item))?.contentKey !== contentKey
      )
    })
    onChange(action ? [...rest, { targetKey, contentKey, action }] : rest)
  }

  function chooseSharing(contentKey: string, value: string) {
    const targets = new Set(shared.get(contentKey)?.map((row) => row.targetKey))
    const rest = decisions.filter(
      (item) => item.contentKey !== contentKey || !targets.has(item.targetKey),
    )
    if (value === 'share' || value === 'independentCopy') {
      for (const targetKey of targets) rest.push({ targetKey, contentKey, action: value })
    }
    onChange(rest)
  }

  const navigationKey = (
    row: Pick<TImportPlan['conflicts'][number], 'targetKey' | 'sourceCollectionKey' | 'nodeKey'>,
  ) => JSON.stringify([row.targetKey, row.sourceCollectionKey, row.nodeKey])
  const operations = new Map(plan.operations.map((row) => [navigationKey(row), row]))
  const navigation = new Map<
    string,
    { targetKey: string; sourceCollectionKey: string; nodeKey: string }
  >()
  for (const row of plan.operations) {
    if (row.retained?.navigationDecision === 'keepLocal') {
      const { targetKey, sourceCollectionKey, nodeKey } = row
      navigation.set(navigationKey(row), { targetKey, sourceCollectionKey, nodeKey })
    }
  }
  for (const issue of plan.conflicts) {
    const { targetKey, sourceCollectionKey, nodeKey } = issue
    const operation = operations.get(navigationKey(issue))
    if (
      !targetKey ||
      !sourceCollectionKey ||
      !nodeKey ||
      issue.dimension === 'content' ||
      (issue.contentKey && operation?.navigationDecision !== 'conflict') ||
      issue.resolution ||
      !['divergentChanges', 'retainedChanged'].includes(issue.code)
    )
      continue
    navigation.set(JSON.stringify([targetKey, sourceCollectionKey, nodeKey]), {
      targetKey,
      sourceCollectionKey,
      nodeKey,
    })
  }
  for (const row of plan.decisions) {
    if ('sourceCollectionKey' in row) {
      const { targetKey, sourceCollectionKey, nodeKey } = row
      navigation.set(JSON.stringify([targetKey, sourceCollectionKey, nodeKey]), {
        targetKey,
        sourceCollectionKey,
        nodeKey,
      })
    }
  }

  const choices = new Map<string, TImportPlan['conflicts']>()
  for (const issue of plan.conflicts) {
    if (issue.code === 'sharedIdentity' && issue.contentKey && shared.has(issue.contentKey))
      continue
    if (
      !issue.targetKey ||
      !issue.contentKey ||
      issue.resolution === 'fixSource' ||
      issue.dimension === 'navigation'
    )
      continue
    if (
      navigation.has(navigationKey(issue)) &&
      ['divergentChanges', 'retainedChanged'].includes(issue.code) &&
      operations.get(navigationKey(issue))?.contentDecision !== 'conflict'
    )
      continue
    const key = JSON.stringify([issue.targetKey, issue.contentKey])
    const group = choices.get(key) ?? []
    group.push(issue)
    choices.set(key, group)
  }

  const mappings = new Map(
    plan.operations
      .filter((row) => row.mappingConfirmation && row.contentKey)
      .map((row) => [JSON.stringify([row.targetKey, row.contentKey]), row]),
  )
  const sharedOverwrites = new Set(
    plan.operations
      .filter(
        (row) => row.shared && row.decision !== 'skip' && row.operation !== 'removalCandidate',
      )
      .map((row) => JSON.stringify([row.targetKey, row.contentKey])),
  )
  const pages = plan.operations.filter(
    (row) =>
      row.nodeType === 'page' && row.decision !== 'skip' && row.operation !== 'removalCandidate',
  )
  const selected = new Set(pages.map((row) => JSON.stringify([row.targetKey, row.contentKey])))
  const overwrites = new Set(
    pages
      .filter((row) => row.contentDecision === 'update')
      .map((row) => JSON.stringify([row.targetKey, row.contentKey])),
  )
  const children = new Map<string, TImportPlan['operations']>()
  for (const row of plan.operations) {
    if (!row.parentKey || row.index === undefined || row.operation === 'removalCandidate') continue
    const key = JSON.stringify([row.targetKey, row.sourceCollectionKey, row.parentKey])
    const siblings = children.get(key) ?? []
    siblings.push(row)
    children.set(key, siblings)
  }

  return (
    <div className={s.changes}>
      {!!plan.warnings?.length && <h3>{t('dsb.doc.bulk_import.job.warnings')}</h3>}
      {plan.warnings?.map((warning) => (
        <div
          className={s.item}
          key={JSON.stringify([
            warning.code,
            warning.path,
            warning.targetKey,
            warning.sourceCollectionKey,
            warning.nodeKey,
          ])}
        >
          <span>
            {t(
              Object.hasOwn(diagnostics, warning.code)
                ? diagnostics[warning.code]
                : 'dsb.doc.bulk_import.job.sourceWarning',
            )}
          </span>
          {warning.code === 'excluded_source' &&
            warning.reason &&
            Object.hasOwn(exclusionReasons, warning.reason) && (
              <span>{t(exclusionReasons[warning.reason])}</span>
            )}
          {safeDiagnostic(warning.path) && <span>{warning.path}</span>}
          {warning.sourceCollectionKey && warning.nodeKey && (
            <span>
              {warning.sourceCollectionKey} / {warning.nodeKey} →{' '}
              {titles.get(warning.targetKey ?? '') ?? warning.targetKey}
            </span>
          )}
        </div>
      ))}
      <div className={s.item}>
        <span>
          {t('dsb.doc.bulk_import.job.selectedCount')} {selected.size}
        </span>
        <span>
          {t('dsb.doc.bulk_import.job.overwriteCount')} {overwrites.size}
        </span>
      </div>
      {plan.units.map((unit) => (
        <div key={unit.unitId} className={s.changes}>
          <span>
            {unit.targetKeys.map((key) => titles.get(key) ?? key).join(' / ')}
            {unit.targetKeys.length > 1 && ' · ' + t('dsb.doc.bulk_import.job.jointCommit')}
          </span>
          {unit.dependencies?.map((edge) => (
            <span key={JSON.stringify(edge)}>
              {titles.get(edge.fromTargetKey) ?? edge.fromTargetKey} →{' '}
              {titles.get(edge.toTargetKey) ?? edge.toTargetKey}
              {' · '}
              {t(
                edge.dependencyType === 'link'
                  ? 'dsb.doc.bulk_import.job.linkDependency'
                  : 'dsb.doc.bulk_import.job.contentDependency',
              )}
              {' · '}
              {edge.key}
            </span>
          ))}
        </div>
      ))}
      <h3>{t('dsb.doc.bulk_import.job.navigation')}</h3>
      {plan.operations.map((row) => (
        <div
          className={s.item}
          key={JSON.stringify([row.targetKey, row.sourceCollectionKey, row.nodeKey])}
        >
          <span>
            {row.sourceCollectionKey} / {row.nodeKey}
          </span>
          {sharedOverwrites.has(JSON.stringify([row.targetKey, row.contentKey])) && (
            <span className={s.conflict}>{t('dsb.doc.bulk_import.job.shared')}</span>
          )}
          {row.pinSkipped && <span role='status'>{t('dsb.doc.bulk_import.job.pinSkipped')}</span>}
          {row.orderNormalized && (
            <span role='status'>
              {t('dsb.doc.bulk_import.job.orderNormalized')}{' '}
              {children
                .get(JSON.stringify([row.targetKey, row.sourceCollectionKey, row.nodeKey]))
                ?.sort((a, b) => a.index! - b.index!)
                .map((child) => child.nodeKey)
                .join(' → ')}
            </span>
          )}
          {row.retained?.contentDecision === 'keepLocal' &&
            !row.decision &&
            row.contentKey &&
            !row.mappingConfirmation && (
              <label className='max-w-full min-w-0 break-all'>
                {t('dsb.doc.bulk_import.job.retained')} {row.contentKey}
                <select
                  className={s.input}
                  disabled={busy}
                  value={
                    decisions.find(
                      (item) =>
                        item.targetKey === row.targetKey && item.contentKey === row.contentKey,
                    )?.action ?? ''
                  }
                  onChange={(event) =>
                    choose(row.targetKey, row.contentKey!, event.currentTarget.value)
                  }
                >
                  <option value=''>{t(labels.keepLocal)}</option>
                  <option value='useSource'>{t(labels.useSource)}</option>
                  <option value='skip'>{t(labels.skip)}</option>
                </select>
              </label>
            )}
          {review && row.comparison && <Difference review={review} row={row} />}
          {row.comparison && <Comparison comparison={row.comparison} />}
          <span>{row.operation}</span>
          <span>{row.navigationDecision}</span>
          <span>{row.contentDecision ?? row.decision}</span>
        </div>
      ))}
      {Array.from(shared, ([contentKey, pages]) => (
        <div className={s.changes} key={contentKey}>
          <label className='max-w-full min-w-0 break-all'>
            {t('dsb.doc.bulk_import.job.sharing')} {contentKey}
            <select
              disabled={busy}
              className={s.input}
              value={sharedChoice(contentKey, pages, decisions)}
              onChange={(event) => chooseSharing(contentKey, event.currentTarget.value)}
            >
              <option value=''>{t('dsb.doc.bulk_import.job.undecided')}</option>
              <option value='share'>{t(labels.share)}</option>
              <option value='independentCopy'>{t(labels.independentCopy)}</option>
            </select>
          </label>
          {pages.map((row) => (
            <span key={JSON.stringify([row.targetKey, row.sourceCollectionKey, row.nodeKey])}>
              {row.sourceCollectionKey} / {row.nodeKey} →{' '}
              {titles.get(row.targetKey) ?? row.targetKey}
            </span>
          ))}
          <span>{t('dsb.doc.bulk_import.job.sharingImpact')}</span>
        </div>
      ))}
      {plan.decisions
        .filter(
          (row) =>
            row.contentKey !== undefined &&
            !shared.has(row.contentKey) &&
            !choices.has(JSON.stringify([row.targetKey, row.contentKey])),
        )
        .map(({ targetKey, contentKey, action }) => (
          <div className={s.item} key={JSON.stringify([targetKey, contentKey])}>
            <span>{titles.get(targetKey) ?? targetKey}</span>
            <span>{t(labels[action])}</span>
            <button
              type='button'
              disabled={
                busy ||
                !decisions.some(
                  (item) => item.targetKey === targetKey && item.contentKey === contentKey,
                )
              }
              className={s.input}
              onClick={() => choose(targetKey, contentKey!, '')}
            >
              {t(
                action === 'skip'
                  ? 'dsb.doc.bulk_import.job.undoSkip'
                  : 'dsb.doc.bulk_import.job.undoDecision',
              )}{' '}
              {contentKey}
            </button>
          </div>
        ))}
      {plan.conflicts.length > 0 && <h3>{t('dsb.doc.bulk_import.job.decisions')}</h3>}
      {plan.conflicts
        .filter(
          (issue) =>
            (issue.code !== 'sharedIdentity' ||
              !issue.contentKey ||
              !shared.has(issue.contentKey)) &&
            (issue.code !== 'sharedAudience' ||
              !sharedOverwrites.has(JSON.stringify([issue.targetKey, issue.contentKey]))),
        )
        .map((issue) => (
          <div className={s.item} key={JSON.stringify(issue)}>
            <span className={s.conflict}>
              {issue.dimension && (
                <span>
                  {t(
                    issue.dimension === 'content'
                      ? 'dsb.doc.bulk_import.job.body'
                      : 'dsb.doc.bulk_import.job.navigation',
                  )}{' '}
                  ·{' '}
                </span>
              )}
              {issue.code === 'sharedAudience'
                ? t('dsb.doc.bulk_import.review.shared_overwrite')
                : t(
                    Object.hasOwn(diagnostics, issue.code)
                      ? diagnostics[issue.code]
                      : 'dsb.doc.bulk_import.job.blocked',
                  )}
            </span>
            {issue.reference && (
              <span>
                {t('dsb.doc.bulk_import.job.reference')}{' '}
                {[
                  issue.reference.sourceCollectionKey,
                  issue.reference.nodeKey,
                  issue.reference.contentKey,
                ]
                  .filter(safeDiagnostic)
                  .join(' / ')}
              </span>
            )}
            {issue.path && <span>{issue.path}</span>}
            {issue.sourceCollectionKey && (
              <span>
                {issue.sourceCollectionKey} / {issue.nodeKey}
              </span>
            )}
            {issue.resolution === 'fixSource' ||
            !issue.targetKey ||
            (!issue.contentKey &&
              !navigation.has(
                JSON.stringify([issue.targetKey, issue.sourceCollectionKey, issue.nodeKey]),
              )) ? (
              <span>{t('dsb.doc.bulk_import.job.fixSource')}</span>
            ) : (
              issue.resolution === 'skip' && <span>{t('dsb.doc.bulk_import.job.skipPage')}</span>
            )}
          </div>
        ))}
      {Array.from(navigation, ([key, identity]) => {
        const matches = (row: TImportDecision) =>
          'sourceCollectionKey' in row &&
          row.targetKey === identity.targetKey &&
          row.sourceCollectionKey === identity.sourceCollectionKey &&
          row.nodeKey === identity.nodeKey
        const current = decisions.find(matches)
        const operation = operations.get(key)
        const retained = operation?.retained?.navigationDecision === 'keepLocal'
        const skipped =
          operation?.contentKey &&
          decisions.some(
            (row) =>
              row.targetKey === identity.targetKey &&
              row.contentKey === operation.contentKey &&
              row.action === 'skip',
          )
        return (
          <div className={s.item} key={key}>
            <span>{titles.get(identity.targetKey) ?? identity.targetKey}</span>
            <label className='max-w-full min-w-0 break-all'>
              {retained && <span>{t('dsb.doc.bulk_import.job.retained')} </span>}
              {t('dsb.doc.bulk_import.job.navigation')} {identity.sourceCollectionKey} /{' '}
              {identity.nodeKey}
              <select
                disabled={busy || !!skipped}
                className={s.input}
                value={current?.action ?? ''}
                onChange={(event) => {
                  if (skipped) return
                  const action = event.currentTarget.value
                  const rest = decisions.filter((row) => !matches(row))
                  onChange(
                    action === 'keepLocal' || action === 'useSource'
                      ? [...rest, { ...identity, action }]
                      : rest,
                  )
                }}
              >
                <option value=''>
                  {retained ? t(labels.keepLocal) : t('dsb.doc.bulk_import.job.undecided')}
                </option>
                <option value='keepLocal'>{t(labels.keepLocal)}</option>
                <option value='useSource'>{t(labels.useSource)}</option>
              </select>
            </label>
          </div>
        )
      })}
      {Array.from(choices, ([key, group]) => {
        const { targetKey, contentKey } = group[0]
        if (!targetKey || !contentKey) return null
        const mapping = mappings.get(key)
        const saved = plan.decisions.find(
          (item) => item.targetKey === targetKey && item.contentKey === contentKey,
        )
        const current = decisions.find(
          (item) => item.targetKey === targetKey && item.contentKey === contentKey,
        )
        const identity = group.some((issue) => issue.code === 'unresolvedIdentity')
        const confirmed = saved?.action.startsWith('confirmMapping')
        const actions = group.some(
          (issue) =>
            issue.resolution === 'skip' ||
            issue.code === 'unresolvedReference' ||
            issue.code === 'ambiguousReference',
        )
          ? (['skip'] as const)
          : identity
            ? mapping
              ? (['skip'] as const)
              : (['skip', 'independentCopy'] as const)
            : confirmed &&
                group.every((issue) =>
                  ['sharedAudience', 'divergentChanges', 'retainedChanged'].includes(issue.code),
                )
              ? (['confirmMappingKeepLocal', 'confirmMappingUseSource', 'skip'] as const)
              : (['keepLocal', 'useSource', 'skip'] as const)
        return (
          <div className={s.item} key={key}>
            <span>{titles.get(targetKey) ?? targetKey}</span>
            {mapping && identity && (
              <label className='max-w-full min-w-0 break-all'>
                <input
                  type='checkbox'
                  disabled={busy}
                  checked={current?.action === 'confirmMapping'}
                  onChange={(event) =>
                    choose(
                      targetKey,
                      contentKey,
                      event.currentTarget.checked ? 'confirmMapping' : '',
                    )
                  }
                />
                {t(labels.confirmMapping)} {mapping.sourceCollectionKey} / {mapping.nodeKey}
                {' → '}
                {titles.get(targetKey) ?? targetKey}
              </label>
            )}
            {mapping && identity && <span>{t('dsb.doc.bulk_import.job.mappingHint')}</span>}
            {confirmed && (
              <button
                type='button'
                disabled={busy || !current}
                onClick={() => choose(targetKey, contentKey, '')}
              >
                {t('dsb.doc.bulk_import.job.undoMapping')} {contentKey}
              </button>
            )}
            <label className='max-w-full min-w-0 break-all'>
              {group.some((issue) => navigation.has(navigationKey(issue))) && (
                <span>{t('dsb.doc.bulk_import.job.body')} </span>
              )}
              {contentKey}
              <select
                disabled={busy}
                className={s.input}
                value={
                  current && actions.some((action) => action === current.action)
                    ? current.action
                    : ''
                }
                onChange={(event) => choose(targetKey, contentKey, event.currentTarget.value)}
              >
                <option value=''>{t('dsb.doc.bulk_import.job.undecided')}</option>
                {actions.map((action) => (
                  <option key={action} value={action}>
                    {t(labels[action])}
                  </option>
                ))}
              </select>
            </label>
          </div>
        )
      })}
    </div>
  )
}
