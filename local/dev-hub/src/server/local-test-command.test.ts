import assert from 'node:assert/strict'
import test from 'node:test'

import {
  assertLocalTestTarget,
  parseUserUIOperation,
  parseLocalTestCommand,
  runCheckedUserUI,
} from './local-test-command.ts'

test('rejects remote Hub targets and deployment environments before doing work', () => {
  for (const origin of [
    'https://example.com',
    'http://192.168.1.2:4310',
    'http://127.0.0.1:4310/redirect',
    'http://user@localhost:4310',
  ])
    assert.throws(() => assertLocalTestTarget(origin, {}))
  for (const key of ['NODE_ENV', 'CLOUDFLARE_ENV', 'ENVIRONMENT', 'MIX_ENV']) {
    for (const value of ['production', 'staging', 'preview'])
      assert.throws(() => assertLocalTestTarget('http://127.0.0.1:4310', { [key]: value }))
  }
  assert.doesNotThrow(() => assertLocalTestTarget('http://127.0.0.1:4310', {}))
})

test('Workspace needs explicit community and user; grants cannot mix scopes or privileged roles', () => {
  const parse = (s: string) => parseLocalTestCommand(s.split(' '))
  assert.throws(() => parse('user open --run demo --as alice'), /community/)
  assert.throws(() => parse('user open --run demo --community home'), /as/)
  assert.throws(() => parse('user create --run ../other --alias alice'))
  assert.throws(() => parse('user create --run demo --url https://example.com'))
  assert.throws(
    () =>
      parse(
        'user grant --run demo --as alice --community home --article abc --permissions article.update --by bob',
      ),
    /exactly one/,
  )
  assert.throws(
    () =>
      parse(
        'user grant --run demo --as alice --community home --role lord --permissions community.update',
      ),
    /cannot be mixed/,
  )
  assert.throws(
    () => parse('user grant --run demo --as alice --community home --permissions community.update'),
    /by/,
  )
  assert.equal(
    parse('communities create --run demo --owner alice --slug demo-one').command,
    'community.create',
  )
  assert.equal(
    parse('user grant --run demo --as alice --community home --role lord').options.role,
    'lord',
  )
})

test('cleanup requires explicit apply and accepts no force or remote target', () => {
  assert.equal(
    parseLocalTestCommand(['user', 'browsers-clean', '--run', 'demo']).command,
    'user.browsers-clean',
  )
  assert.equal(parseLocalTestCommand(['cleanup', 'run', '--run', 'demo']).options.apply, undefined)
  assert.equal(
    parseLocalTestCommand(['cleanup', 'run', '--run', 'demo', '--apply']).options.apply,
    true,
  )
  assert.throws(() => parseLocalTestCommand(['cleanup', 'run', '--run', 'demo', '--force']))
  assert.throws(() =>
    parseLocalTestCommand(['cleanup', 'run', '--run', 'demo', '--url', 'https://example.com']),
  )
})

test('Article fixtures require a registered user selector, explicit community and post thread', () => {
  const base = [
    'articles',
    'create',
    '--run',
    'demo',
    '--as',
    'owner',
    '--community',
    'home',
    '--thread',
    'post',
  ]
  assert.equal(parseLocalTestCommand(base).command, 'article.create')
  assert.equal(parseLocalTestCommand([...base, '--key', 'primary']).options.key, 'primary')
  assert.equal(parseLocalTestCommand([...base, '--publish']).options.publish, true)
  assert.equal(parseLocalTestCommand(base).options.publish, undefined)
  assert.throws(() => parseLocalTestCommand([...base, '--publish', '--publish']))
  assert.throws(() => parseLocalTestCommand(base.slice(0, -2)), /thread post/)
  assert.throws(() => parseLocalTestCommand([...base.slice(0, -1), 'doc']), /thread post/)
  assert.throws(() => parseLocalTestCommand([...base, '--key', '../other']))
  assert.throws(() => parseLocalTestCommand([...base, '--author-id', '42']))
  assert.throws(() => parseLocalTestCommand([...base, '--url', 'https://example.com']))
})

test('user UI commands parse only bounded, accessible operations and require their app scope', () => {
  const base = ['user', 'ui', '--run', 'demo', '--as', 'editor', '--community', 'demo-one']
  assert.equal(
    parseLocalTestCommand([...base, '--app', 'community', '--op', 'snapshot']).command,
    'user.ui',
  )
  assert.deepEqual(parseUserUIOperation('click', { role: 'button', name: 'Save' }), {
    op: 'click',
    role: 'button',
    name: 'Save',
  })
  assert.deepEqual(
    parseUserUIOperation('fill', { role: 'textbox', name: 'Title', value: 'New title' }),
    { op: 'fill', role: 'textbox', name: 'Title', value: 'New title' },
  )
  assert.deepEqual(parseUserUIOperation('press', { key: 'Enter' }), { op: 'press', key: 'Enter' })
  assert.deepEqual(parseUserUIOperation('assert-text', { text: 'Saved' }), {
    op: 'assert-text',
    text: 'Saved',
  })
  assert.throws(() => parseLocalTestCommand([...base, '--op', 'snapshot']), /--app is required/)
  assert.throws(
    () => parseUserUIOperation('snapshot', { path: '/demo/docs' }),
    /Unexpected UI option/,
  )
  assert.throws(
    () => parseUserUIOperation('click', { role: 'button', name: '' }),
    /accessible role and name/,
  )
  assert.throws(
    () => parseUserUIOperation('click', { role: 'document', name: 'Save' }),
    /accessible role and name/,
  )
  assert.throws(
    () => parseUserUIOperation('fill', { role: 'button', name: 'Save', value: 'x' }),
    /textbox or combobox/,
  )
  assert.throws(
    () => parseUserUIOperation('fill', { role: 'textbox', name: 'Title', value: 'x'.repeat(1001) }),
    /bounded value/,
  )
  assert.throws(() => parseUserUIOperation('press', { key: 'Control+C' }), /not allowed/)
  assert.throws(
    () => parseUserUIOperation('assert-text', { text: 'x'.repeat(251) }),
    /bounded visible text/,
  )
  assert.throws(() =>
    parseLocalTestCommand([...base, '--app', 'community', '--op', 'click', '--selector', 'body']),
  )
})

test('user UI checks run/alias/community permission before operating the selected profile', async () => {
  const events: string[] = []
  const result = await runCheckedUserUI(
    {
      run: 'demo',
      alias: 'editor',
      community: 'demo-one',
      app: 'community',
      operation: { op: 'snapshot' },
    },
    async (body) => {
      events.push('check')
      assert.deepEqual(body, {
        command: 'user.check',
        alias: 'editor',
        community: 'demo-one',
        app: 'community',
      })
      return { login: 'synthetic-editor' }
    },
    async (user, operation) => {
      events.push('operate')
      assert.deepEqual(user, {
        run: 'demo',
        alias: 'editor',
        community: 'demo-one',
        login: 'synthetic-editor',
        app: 'community',
        headless: false,
      })
      assert.deepEqual(operation, { op: 'snapshot' })
      return { visibleText: 'Queue member page' }
    },
  )
  assert.deepEqual(events, ['check', 'operate'])
  assert.deepEqual(result, { visibleText: 'Queue member page' })

  let operated = false
  await assert.rejects(
    runCheckedUserUI(
      {
        run: 'demo',
        alias: 'outsider',
        community: 'demo-one',
        app: 'workspace',
        operation: { op: 'snapshot' },
      },
      async () => Promise.reject(new Error('admin_required')),
      async () => {
        operated = true
      },
    ),
    /admin_required/,
  )
  assert.equal(operated, false)
})

test('allows an exact unnamed textbox for bounded editor input', () => {
  assert.deepEqual(
    parseUserUIOperation('fill', { role: 'textbox', name: '', value: 'Queue body' }),
    { op: 'fill', role: 'textbox', name: '', value: 'Queue body' },
  )
})

test('受管UI CLI仅开放具名视口与无参数历史，保留既有seed case dispatch', () => {
  for (const preset of ['desktop', 'tablet', 'narrow'])
    assert.deepEqual(parseUserUIOperation('viewport', { preset }), { op: 'viewport', preset })
  for (const op of ['back', 'forward']) assert.deepEqual(parseUserUIOperation(op, {}), { op })
  assert.throws(() => parseUserUIOperation('viewport', { preset: 'narrow', width: '900' }))
  assert.throws(() => parseUserUIOperation('back', { path: '/other' }))
  assert.throws(() => parseUserUIOperation('viewport', { preset: 'custom' }))
  assert.equal(
    parseLocalTestCommand([
      'user',
      'ui',
      '--run',
      'demo',
      '--as',
      'owner',
      '--community',
      'home',
      '--app',
      'workspace',
      '--op',
      'viewport',
      '--preset',
      'narrow',
    ]).options.preset,
    'narrow',
  )
  assert.equal(
    parseLocalTestCommand([
      'case',
      'monitor-v3',
      '--run',
      'demo',
      '--as',
      'owner',
      '--community',
      'home',
    ]).command,
    'case.monitor-v3',
  )
})

test('主题模拟CLI仅开放两个具名模式，不接受任意媒体或脚本', () => {
  for (const scheme of ['light', 'dark'])
    assert.deepEqual(parseUserUIOperation('color-scheme', { scheme }), {
      op: 'color-scheme',
      scheme,
    })
  assert.throws(() => parseUserUIOperation('color-scheme', { scheme: 'system' }))
  assert.throws(() => parseUserUIOperation('color-scheme', { scheme: 'dark', script: 'x' }))
})
