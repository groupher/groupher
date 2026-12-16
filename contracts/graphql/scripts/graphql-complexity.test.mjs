import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const script = fileURLToPath(new URL('./graphql-complexity.mjs', import.meta.url))

function strictReplay(rewrite) {
  const preload = `
    import childProcess from 'node:child_process'
    import { syncBuiltinESMExports } from 'node:module'
    const run = childProcess.spawnSync
    childProcess.spawnSync = (command, args, options) => {
      const samples = (${rewrite})(JSON.parse(options.input))
      return run(command, args, {...options, input: JSON.stringify(samples)})
    }
    syncBuiltinESMExports()
  `

  const url = `data:text/javascript;base64,${Buffer.from(preload).toString('base64')}`
  const result = spawnSync(process.execPath, ['--import', url, script, '--check'], {
    encoding: 'utf8',
    timeout: 120_000,
  })
  assert.ifError(result.error)
  return result
}

test('strict replay fails when RefreshBrowserSession is missing but Auth still has operations', () => {
  const result = strictReplay((samples) => {
    if (!samples.some((sample) => sample.name === 'RefreshBrowserSession')) {
      throw new Error('RefreshBrowserSession was missing before the test')
    }
    return samples.filter((sample) => sample.name !== 'RefreshBrowserSession')
  })

  assert.equal(result.status, 1)
  assert.match(
    result.stderr,
    /缺少必测内部操作.*\nbackend\/auth\/src\/auth\.ts: RefreshBrowserSession/,
  )
})

test('strict replay fails if a declared rejecting boundary is missing', () => {
  const result = strictReplay((samples) =>
    samples.filter(
      (sample) => sample.name !== 'TicketSearch' || sample.scenario !== 'budget-offset-81',
    ),
  )
  assert.equal(result.status, 1)
  assert.match(result.stderr, /缺少或不符合清单的分页样本：[\s\S]*TicketSearch: budget-offset-81/)
})

test('strict replay requires large callers, zero-cost fixtures and SSR cursor rows', () => {
  const result = strictReplay((samples) =>
    samples.filter(
      (sample) =>
        sample.scenario !== 'caller-offset-100' &&
        sample.scenario !== 'direct-offset-100' &&
        !sample.name.startsWith('ZeroCost') &&
        sample.scenario !== 'cursor-route-inputs',
    ),
  )
  assert.equal(result.status, 1)
  for (const [name, scenario] of [
    ['TicketAssigneeCandidates', 'caller-offset-100'],
    ['TicketTimelinePage', 'caller-offset-100'],
    ['PagedCredentials', 'direct-offset-100'],
    ['ZeroCostSubscriptions', 'default'],
    ['ZeroCostSubscriptions', 'cursor-100'],
    ['ZeroCostKanban', 'offset-20'],
    ['PagedPosts', 'cursor-route-inputs'],
    ['PagedChangelogs', 'cursor-route-inputs'],
  ]) {
    assert.ok(result.stderr.includes(`${name}: ${scenario}`), result.stderr)
  }
})

test('strict replay rejects incorrect offset and cursor sizes even if both exceed budget', () => {
  const result = strictReplay((samples) => {
    const offset = samples.find(
      (sample) => sample.name === 'TicketSearch' && sample.scenario === 'budget-offset-81',
    )
    offset.variables.pagi.offset.size = 100
    const cursor = samples.find(
      (sample) => sample.name === 'PagedComments' && sample.scenario === 'budget-cursor-90',
    )
    cursor.variables.pagi.cursor.first = 100
    const credentials = samples.find(
      (sample) => sample.name === 'PagedCredentials' && sample.scenario === 'direct-offset-20',
    )
    credentials.variables.pagi.size = 100
    return samples
  })

  assert.equal(result.status, 1)
  assert.match(result.stderr, /TicketSearch: budget-offset-81/)
  assert.match(result.stderr, /PagedComments: budget-cursor-90/)
  assert.match(result.stderr, /PagedCredentials: direct-offset-20/)
})

test('strict replay requires native complexity rejection and retains SSR route variants', () => {
  const result = strictReplay((samples) => {
    for (const name of ['TicketKanbanInternal', 'TicketKanban', 'PagedPosts', 'PagedChangelogs']) {
      const alternate = samples.find(
        (sample) =>
          sample.kind === 'ssr' &&
          sample.name === name &&
          sample.scenario === 'alternate-route-inputs',
      )
      if (
        alternate?.variables.pagi.offset.size !== 17 ||
        alternate?.variables.pagi.offset.configRevision !== 7
      ) {
        throw new Error(`Missing SSR override for ${name}`)
      }
    }

    const incorrectlyAllowed = samples.find(
      (sample) => sample.name === 'TicketSearch' && sample.scenario === 'budget-offset-81',
    )
    incorrectlyAllowed.document = 'query TicketSearch { __typename }'
    const invalid = samples.find(
      (sample) => sample.name === 'TicketSearch' && sample.scenario === 'budget-offset-100',
    )
    invalid.document = 'query TicketSearch { unknownField }'
    return samples
  })

  assert.equal(result.status, 1)
  const rows = result.stdout
    .split('\n')
    .filter((line) => line.startsWith('{'))
    .map(JSON.parse)
  for (const scenario of ['budget-offset-81', 'budget-offset-100']) {
    const row = rows.find(
      (sample) => sample.name === 'TicketSearch' && sample.scenario === scenario,
    )
    assert.equal(row?.outcome, 'unexpected')
    if (scenario === 'budget-offset-81') {
      assert.equal(row.rejection, null)
      assert.equal(row.score, 0)
      assert.equal(row.errors, undefined)
    } else {
      assert.match(row.errors[0], /unknownField/)
    }
  }
})
