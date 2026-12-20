import { expect, test } from 'vitest'

import { validateObservationSearch } from './search'

test('API deep links retain trusted long request and numeric decision identities', () => {
  const requestId = `request-${'a'.repeat(110)}`
  expect(validateObservationSearch({ recordId: requestId }, 'api')).toMatchObject({
    recordId: requestId,
    recordType: 'REQUESTS',
  })
  expect(
    validateObservationSearch({ recordId: '78599', recordType: 'DECISIONS' }, 'api'),
  ).toMatchObject({
    recordId: '78599',
    recordType: 'DECISIONS',
  })
  expect(validateObservationSearch({ recordId: 'a'.repeat(129) }, 'api')?.recordId).toBeUndefined()
})

test('Logs and MCP keep UUID identities and findings never accept opaque API identities', () => {
  expect(validateObservationSearch({ recordId: '78599', findingId: '78599' })).toMatchObject({
    recordId: undefined,
    findingId: undefined,
    recordType: undefined,
  })
})

test('API detail navigation keeps its independent type without changing the list filter type', () => {
  expect(
    validateObservationSearch(
      { recordId: '203', recordType: 'REQUESTS', detailRecordType: 'DECISIONS', status: 200 },
      'api',
    ),
  ).toMatchObject({
    recordId: '203',
    recordType: 'REQUESTS',
    detailRecordType: 'DECISIONS',
    status: 200,
  })
  expect(
    validateObservationSearch({ detailRecordType: 'DECISIONS' })?.detailRecordType,
  ).toBeUndefined()
})
