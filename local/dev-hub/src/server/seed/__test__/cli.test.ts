import assert from 'node:assert/strict'
import test from 'node:test'

import { runHubCommand } from '../../cli.ts'
import { parseLocalTestCommand } from '../../local-test-command.ts'
import { formatSeedResult, mapSeedCommand } from '../cli.ts'

test('JSON results identify the checkout and run and retain cleanup status', () => {
  assert.deepEqual(
    formatSeedResult(['cleanup', 'run', '--run', 'demo', '--json'], '/checkout', {
      status: 'partial',
      blockers: ['pending'],
    }),
    {
      environment: '/checkout',
      run: 'demo',
      command: 'cleanup run',
      status: 'partial',
      result: { status: 'partial', blockers: ['pending'] },
    },
  )
  assert.deepEqual(formatSeedResult(['home', 'prepare', '--json'], '/checkout', { slug: 'home' }), {
    environment: '/checkout',
    run: 'home',
    command: 'home prepare',
    status: 'completed',
    result: { slug: 'home' },
  })
})

test('seed help is available without a Hub or database', async () => {
  const unavailable: typeof fetch = async () => {
    throw new Error('help must not contact a service')
  }
  const help = await runHubCommand(['seed', '--help'], unavailable)
  assert.match(String(help), /community create/)
  assert.match(String(help), /cleanup run/)
})

test('seed commands use the managed fixture parser', () => {
  const input = [
    'community',
    'create',
    '--run',
    'demo',
    '--owner',
    'alice',
    '--slug',
    'demo',
    '--json',
  ]
  const mapped = mapSeedCommand(input)
  assert.deepEqual(parseLocalTestCommand(mapped), {
    command: 'community.create',
    options: { run: 'demo', owner: 'alice', slug: 'demo' },
  })
  assert.equal(
    parseLocalTestCommand(mapSeedCommand(['cleanup', 'run', '--run', 'demo'])).command,
    'cleanup.run',
  )
  assert.deepEqual(parseLocalTestCommand(mapSeedCommand(['home', 'prepare', '--json'])), {
    command: 'home.prepare',
    options: { run: 'home' },
  })
  assert.equal(
    parseLocalTestCommand(
      mapSeedCommand([
        'community',
        'request-destroy',
        '--run',
        'demo',
        '--slug',
        'demo',
        '--by',
        'alice',
      ]),
    ).command,
    'community.request-destroy',
  )
  assert.throws(
    () => mapSeedCommand(['community', 'create', '--run', 'demo', '--owner', 'alice']),
    /slug/,
  )
  assert.throws(() => mapSeedCommand(['actors', 'create', '--run', 'demo']))
})
