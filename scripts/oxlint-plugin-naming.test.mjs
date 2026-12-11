import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

import { isGetName, isKindName, wordsOf } from './oxlint-plugin-naming.mjs'

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const oxlint = path.join(repoRoot, 'node_modules', '.bin', 'oxlint')
const fixtureRoot = path.join(repoRoot, 'scripts', 'fixtures', 'oxlint-naming')

const lint = (...files) =>
  JSON.parse(
    execFileSync(oxlint, ['-c', 'scripts/fixtures/oxlint-naming/fixture.oxlintrc.json', '-f', 'json', ...files], {
      cwd: repoRoot,
      encoding: 'utf8',
    }),
  )

const namingDiagnostics = (report, rule) =>
  (report.diagnostics ?? []).filter((diagnostic) => diagnostic.code?.includes(rule))

test('splits camelCase, snake_case, and kebab-case names into words', () => {
  assert.deepEqual(wordsOf('targetKind'), ['target', 'kind'])
  assert.deepEqual(wordsOf('KIND_LABEL'), ['kind', 'label'])
  assert.deepEqual(wordsOf('TServiceConfigKind'), ['t', 'service', 'config', 'kind'])
  assert.deepEqual(wordsOf('quoted-kind'), ['quoted', 'kind'])
  assert.deepEqual(wordsOf('fallbackIndex'), ['fallback', 'index'])
})

test('matches kind as a word, not as an arbitrary substring', () => {
  assert.equal(isKindName('kind'), true)
  assert.equal(isKindName('targetKind'), true)
  assert.equal(isKindName('KIND_LABEL'), true)
  assert.equal(isKindName('TArticleKind'), true)
  assert.equal(isKindName('fallbackIndex'), false)
  assert.equal(isKindName('tickIndexesFor'), false)
  assert.equal(isKindName('kindness'), false)
})

test('matches the get_ prefix only', () => {
  assert.equal(isGetName('get_public'), true)
  assert.equal(isGetName('getPublic'), false)
  assert.equal(isGetName('forget_value'), false)
})

test('reports kind definitions and leaves reads and imports alone', () => {
  const report = lint(
    'scripts/fixtures/oxlint-naming/bad-kind.ts',
    'scripts/fixtures/oxlint-naming/good.ts',
  )
  const kind = namingDiagnostics(report, 'no-kind-field')
  const get = namingDiagnostics(report, 'no-get-prefix')

  assert.equal(kind.length >= 7, true)
  assert.equal(get.length, 0)
  assert.equal(
    kind.some((diagnostic) => diagnostic.labels?.[0]?.span?.line === 4),
    true,
  )
})

test('reports get_ definitions and leaves get_ reads alone', () => {
  const report = lint(
    'scripts/fixtures/oxlint-naming/bad-get.ts',
    'scripts/fixtures/oxlint-naming/good.ts',
  )
  const get = namingDiagnostics(report, 'no-get-prefix')

  assert.equal(get.length >= 4, true)
  assert.equal(
    get.some((diagnostic) => diagnostic.labels?.[0]?.span?.line === 1),
    true,
  )
})

test('checks declarations without duplicating parameter properties or destructuring keys', () => {
  const report = lint('scripts/fixtures/oxlint-naming/bad-declare.ts')
  const kind = namingDiagnostics(report, 'no-kind-field')

  assert.equal(kind.length, 6)
  assert.equal(
    kind.filter((diagnostic) => diagnostic.labels?.[0]?.span?.line === 10).length,
    1,
  )
  assert.equal(
    kind.filter((diagnostic) => diagnostic.labels?.[0]?.span?.line === 17).length,
    1,
  )
})

test('reports no naming diagnostics in the good fixture', () => {
  const report = lint('scripts/fixtures/oxlint-naming/good.ts')

  assert.equal(namingDiagnostics(report, 'groupher-naming').length, 0)
})
