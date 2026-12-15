import assert from 'node:assert/strict'
import { test } from 'node:test'

import { withBundleObserver } from './bundle-ci-base.mjs'

test('adds only the observation import and plugin to a pre-observer build', () => {
  const source = 'export default defineConfig({\n  plugins: [production()],\n})\n'
  const observed = withBundleObserver(source, 'landing')
  assert.match(
    observed,
    /import \{ observeIconBundle \} from '\.\.\/icons\/scripts\/bundle-build-plugin\.ts'/,
  )
  assert.match(observed, /plugins: \[\s+observeIconBundle\('landing'\),\s+production\(\)\],/)
  assert.equal(withBundleObserver(observed, 'landing'), observed)
})

test('refuses to apply instrumentation twice or to a different plugin shape', () => {
  assert.throws(() => withBundleObserver('  plugins: []\n  plugins: []', 'widget'))
  assert.throws(() => withBundleObserver("import { observeIconBundle } from './unknown'", 'widget'))
})
