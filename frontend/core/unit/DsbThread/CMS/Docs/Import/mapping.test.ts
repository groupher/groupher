import { expect, it } from 'vitest'

import { mapSource, retainedDecisions } from './mapping'

it('merges sources into one target, omits skipped sources and drops stale decisions', () => {
  const cloud = { targetKey: 'cloud', existingCollectionId: 'c', sourceCollectionKeys: ['a'] }
  const desktop = { targetKey: 'desktop', existingCollectionId: 'd', sourceCollectionKeys: ['b'] }
  const initial = [cloud, desktop]
  const next = mapSource(initial, 'b', cloud)
  expect(next).toEqual([{ ...cloud, sourceCollectionKeys: ['a', 'b'] }])
  expect(mapSource(next, 'a')).toEqual([{ ...cloud, sourceCollectionKeys: ['b'] }])
  expect(
    retainedDecisions(initial, next, [
      { targetKey: 'cloud', contentKey: 'intro', action: 'keepLocal' },
      { targetKey: 'desktop', contentKey: 'intro', action: 'share' },
    ]),
  ).toEqual([])
  expect(initial).toEqual([cloud, desktop])
})
