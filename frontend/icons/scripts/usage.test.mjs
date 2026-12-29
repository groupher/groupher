import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'

import { scanModule } from './scan-usage.mjs'
import { captureSnapshot, reportMetadata, stableHash } from './snapshot.mjs'

const file = 'frontend/workspace/src/settings.tsx'

test('audits static Gallery members in JSX, conditional expressions and finite configuration', () => {
  const result = scanModule(
    'frontend/icons/app/src/catalog.tsx',
    `
    import * as Glyph from '@groupher/icons/site'
    import * as Brand from '@groupher/icons/logos'
    const actions = [{ Icon: Glyph.Close }, { Icon: Glyph.Create }]
    const Selected = showing ? Glyph.Checked : Glyph.Check
    const icon = <Glyph.Close size='lg' />
    const logo = <Brand.GitHub />
  `,
  )
  assert.deepEqual(result.violations, [])
  assert.equal(result.references.filter(({ use }) => use === 'configuration').length, 2)
  assert.deepEqual(
    result.references
      .filter(({ use }) => use !== 'import')
      .map(({ name }) => name)
      .sort(),
    ['Check', 'Checked', 'Close', 'Close', 'Create', 'GitHub'],
  )
})

test('requires canonical namespace imports for business JSX and allows aggregate entries in Gallery', () => {
  const aggregate = `
    import * as Icon from '@groupher/icons/site'
    import { Close } from '@groupher/icons/site'
    import * as Logo from '@groupher/icons/logos'
    import { GitHub } from '@groupher/icons/logos'
    const examples = <><Icon.Close /><Close /><Logo.GitHub /><GitHub /></>
  `
  assert.deepEqual(
    scanModule(file, aggregate).violations.map(({ rule }) => rule),
    Array(2).fill('react-icon-namespace-import'),
  )
  assert.deepEqual(scanModule('frontend/icons/app/src/catalog.tsx', aggregate).violations, [])

  const singleGlyphs = `
    import Close from '@groupher/icons/site/Close'
    import GitHub from '@groupher/icons/logos/GitHub'
    const examples = <><Close /><GitHub /></>
  `
  assert.deepEqual(
    scanModule(file, singleGlyphs).violations.map(({ rule }) => rule),
    Array(2).fill('react-icon-subpath'),
  )
})

test('flags dynamic, literal-computed and escaped namespace access, through the canonical binding', () => {
  const result = scanModule(
    file,
    `
    import * as Icon from '@groupher/icons/site'
    const key: keyof typeof Icon = 'Close'
    const Dynamic = Icon[key]
    const Literal = Icon['Close']
    const safe = Icon.Close
    const optional = Icon?.Close
    const spread = { ...Icon }
    const shallowCopy = Icon
    const { Close } = Icon
    fn(Icon)
    Object.keys(Icon)
    export { Icon as AllIcons }
    export * as Brands from '@groupher/icons/logos'
  `,
  )
  assert.equal(
    result.violations.filter(({ rule }) => rule === 'namespace-computed-access').length,
    2,
  )
  assert.equal(result.violations.filter(({ rule }) => rule === 'namespace-escape').length, 7)
  assert.equal(result.violations.filter(({ rule }) => rule === 'icon-entry-indirection').length, 1)
})

test('uses lexical binding, including class members, shorthand properties, loops and hoisting', () => {
  const result = scanModule(
    file,
    `
    import * as Icon from '@groupher/icons/site'
    function a(Icon) { Icon[unknown] }
    const withPattern = ({ nested: { Icon } }) => Icon[unknown]
    const o = { Icon: null, close: Icon.Close }
    {
      Icon[unknown]
      const Icon = { unknown: 1 }
    }
    function b() {
      Icon[unknown]
      if (true) { var Icon = null }
    }
    for (const Icon of foobar) { Icon[unknown] }
    try {} catch (Icon) { Icon[unknown] }
    const c = class Icon { private f() { return Icon[unknown] } }
    for (const glyph of [Icon.Close]) { glyph[unknown] }
    function breakout() { return { Icon } }
  `,
  )
  assert.deepEqual(
    result.violations.map(({ rule }) => rule),
    ['namespace-escape'],
  )
})

test('follows static import aliases and reports linked Salon risks, fixed IconHub and selectable IconHub separately', () => {
  const source = `
    import Close from '~/icons/CloseLight'
    import Hub from '~/ui/IconHub'
    import useSalon from './salon'
    function Toolbar() {
      const s = useSalon()
      const provider = 'phosphor'
      return <div><Close aria-label='Close' className={s.close}/><Hub provider={provider} icon='copy' /></div>
    }
  `
  const context = {
    resolve: (_from, specifier) =>
      ({
        '~/icons/CloseLight': 'frontend/core/icons/CloseLight.tsx',
        '~/ui/IconHub': 'frontend/core/ui/IconHub/index.tsx',
        './salon': 'frontend/workspace/src/salon.ts',
      })[specifier],
    read: () =>
      "export default () => ({close: 'bg-current size-4 rotate-180 group-hover:text-title'})",
  }
  const result = scanModule(file, source, context)
  const close = result.references.find(({ use, name }) => use === 'jsx' && name === 'CloseLight')
  assert.deepEqual(close.styleRisks.sort(), [
    'background',
    'color',
    'interaction',
    'mask',
    'rotation',
    'size',
  ])
  assert.equal(close.useTitle, 'Close')
  assert.equal(close.styleSources[0].file, 'frontend/workspace/src/salon.ts')
  const hub = result.references.find(({ use }) => use === 'iconhub-jsx')
  assert.equal(hub.classification, 'system')
  assert.equal(hub.provider, 'phosphor')
  assert.ok(hub.styleRisks.includes('mask'))
  assert.equal(result.violations.filter(({ rule }) => rule === 'system-iconhub').length, 1)
  const selected = scanModule(
    'frontend/core/render/MarkerRender/IconNode.tsx',
    "import Hub from '~/ui/IconHub'; <Hub provider={value.provider} icon={value.name} />",
    context,
  )
  assert.equal(
    selected.references.find(({ use }) => use === 'iconhub-jsx').classification,
    'selectable',
  )
  assert.equal(selected.unresolved[0].reason, 'persisted-iconhub')
})

test('follows static barrels and direct resource paths, rejects package bypasses and graph escapes', () => {
  const source = `
    import { Aliased } from './barrel'
    import { NotPublic } from '@groupher/icons/site/generated/internal'
    import { ArrowLeft } from 'lucide-react'
    const shape = <Aliased />
    const svg = '/icons/phosphor/arrow-up.svg'
    const other = import('./assets/' + glyphName)
    const route = import('@groupher/icons/site')
  `
  const result = scanModule(file, source, {
    resolve: (_file, specifier) =>
      specifier === './barrel'
        ? 'frontend/workspace/src/barrel.ts'
        : specifier === '~/icons/Arrow'
          ? 'frontend/core/icons/Arrow.tsx'
          : undefined,
    modules: new Map([
      [
        'frontend/workspace/src/barrel.ts',
        {
          exports: new Map([['Aliased', { moduleName: '~/icons/Arrow', member: 'default' }]]),
          stars: [],
        },
      ],
    ]),
  })
  assert.ok(result.references.some(({ name, use }) => name === 'Arrow' && use === 'jsx'))
  assert.ok(
    result.references.some(({ name, provider }) => name === 'arrow-up' && provider === 'phosphor'),
  )
  assert.ok(result.unresolved.some(({ reason }) => reason === 'dynamic-import'))
  assert.deepEqual([...new Set(result.violations.map(({ rule }) => rule))].sort(), [
    'icon-entry-indirection',
    'legacy-icon-import',
    'private-icon-entry',
    'provider-import',
  ])
})

test('snapshot and report fingerprints distinguish changes, deletions, inputs and measurement conditions', (t) => {
  const root = mkdtempSync(path.join(tmpdir(), 'groupher-icons-snapshot-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const git = (...args) => execFileSync('git', args, { cwd: root, stdio: 'ignore' })
  git('init')
  git('config', 'user.name', 'Test')
  git('config', 'user.email', 'test@example.com')
  mkdirSync(path.join(root, 'frontend/core/icons'), { recursive: true })
  mkdirSync(path.join(root, 'docs'))
  const source = 'frontend/core/icons/Close.tsx'
  const untracked = 'frontend/core/icons/Add.tsx'
  const write = (file, text) => writeFileSync(path.join(root, file), text)
  write(source, '<svg />')
  write('docs/README.md', '# readme')
  git('add', '.')
  git('commit', '-m', 'fixture')

  const conditions = { cache: 'cold', host: 'workspace', compression: { brotli: 6 } }
  const metadata = (snapshot, options) =>
    reportMetadata(snapshot, { toolVersion: 'test', conditions, ...options })
  const initial = captureSnapshot(root)
  const baseline = metadata(initial)
  write('frontend/core/icons/usage-report.json', '{}')
  write('docs/README.md', '# a new heading')
  const docEdit = captureSnapshot(root)
  assert.equal(initial.snapshotId, docEdit.snapshotId)
  assert.equal(baseline.inputHash, metadata(docEdit).inputHash)
  write(untracked, '<svg><path /></svg>')
  const addition = captureSnapshot(root)
  assert.notEqual(initial.snapshotId, addition.snapshotId)
  assert.notEqual(baseline.inputHash, metadata(addition).inputHash)
  assert.equal(
    baseline.comparisonHash,
    metadata(addition, { experiment: { provider: 'lucide' } }).comparisonHash,
  )
  rmSync(path.join(root, untracked))
  assert.equal(initial.snapshotId, captureSnapshot(root).snapshotId)
  write(source, '<svg><rect /></svg>')
  assert.notEqual(baseline.inputHash, metadata(captureSnapshot(root)).inputHash)
  git('rm', '-f', source)
  const deletion = metadata(captureSnapshot(root))
  assert.notEqual(baseline.snapshotId, deletion.snapshotId)
  assert.deepEqual(deletion.inputScope.deleted, [source])
  assert.equal(baseline.comparisonHash, deletion.comparisonHash)
  assert.notEqual(
    baseline.comparisonHash,
    metadata(captureSnapshot(root), { conditions: { ...conditions, cache: 'warm' } })
      .comparisonHash,
  )
  assert.equal(stableHash({ b: 2, a: 1 }), stableHash({ a: 1, b: 2 }))
})
test('detects unsupported browser entry points and stale test mock aliases', () => {
  const widget = scanModule(
    'frontend/widget/src/runtime/index.ts',
    `
    import Close from '@groupher/icons/site/Close'
    import notice from '@groupher/icons/artwork/nation/JP'
    import { createElement } from 'react'
  `,
  )
  assert.deepEqual(
    widget.violations.map(({ rule }) => rule),
    ['react-icon-subpath', ...Array(3).fill('widget-react-dependency')],
  )
  const fixture = scanModule(
    'frontend/core/ui/example.test.tsx',
    `
    vi.mock('~/icons/Close')
    import type { TIconName } from '~/ui/IconHub/icons'
  `,
  )
  assert.deepEqual(
    fixture.violations.map(({ rule }) => rule),
    ['legacy-icon-import', 'legacy-iconhub-import'],
  )
})

test('allows gallery-owned dynamic preview and observer injection in host build config only', () => {
  const preview = scanModule(
    'frontend/icons/app/src/GlyphPreview.tsx',
    `
    import * as Icon from '@groupher/icons/site'
    const preview = Icon[name as keyof typeof Icon]
  `,
  )
  assert.deepEqual(preview.violations, [])
  assert.ok(preview.unresolved.every(({ reason }) => reason === 'gallery-dynamic-access'))
  for (const tool of ['bundle-build-plugin', 'logo-assets']) {
    const plugin = `import { icons } from '../icons/scripts/${tool}'`
    const context = { resolve: () => `frontend/icons/scripts/${tool}.ts` }
    assert.deepEqual(scanModule('frontend/workspace/app.config.ts', plugin, context).violations, [])
    assert.equal(
      scanModule('frontend/workspace/src/index.ts', plugin, context).violations[0].rule,
      'private-icon-entry',
    )
  }
})

test('inventories preserved editorial illustration and records clickable wrapper style separately', () => {
  const result = scanModule(
    file,
    `
    import Japan from '@groupher/icons/artwork/nation/JP'
    export const Select = () => <button aria-label='日本語' className='bg-title hover:bg-link'>
      <Japan className='size-6' />
    </button>
  `,
  )
  assert.deepEqual(result.violations, [])
  const asset = result.references.find(({ use }) => use === 'jsx')
  assert.equal(asset.classification, 'artwork')
  assert.equal(asset.name, 'JP')
  assert.equal(asset.useTitle, '日本語')
  assert.deepEqual(asset.styleRisks, ['size'])
  assert.deepEqual(asset.wrapperStyleRisks, ['background', 'interaction'])
})
