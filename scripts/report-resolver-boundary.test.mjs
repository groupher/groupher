import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { scanResolverSources } from './report-resolver-boundary.mjs'

const fixture = 'scripts/fixtures/resolver-boundary/pre-migration.ex'

const run = (...args) =>
  spawnSync(process.execPath, ['scripts/report-resolver-boundary.mjs', '--format=json', ...args], {
    encoding: 'utf8',
  })

test('detects the old schema and batch calls with their canonical targets', () => {
  const results = scanResolverSources([fixture])
  assert.deepEqual(
    results.map(({ rule, relatedRules, module, function: name, arity }) => [
      rule,
      relatedRules,
      module,
      name,
      arity,
    ]),
    [
      [
        'callback_target',
        ['context_internal_call'],
        'GroupherServer.CMS.Communities',
        'tag_group_titles',
        2,
      ],
      ['context_internal_call', [], 'GroupherServer.CMS.Dashboard.ThemePreset', 'options', 0],
      [
        'context_internal_call',
        [],
        'GroupherServer.CMS.Dashboard.ThirdPartyAnalytics',
        'enabled_valid_configs',
        1,
      ],
    ],
  )
})

test('does not let a report-only callback hide an associated strict rule', () => {
  const input = '--file=scripts/fixtures/resolver-boundary/callback-only.ex'
  assert.equal(run(input).status, 0)
  const result = run(input, '--strict=context_internal_call')
  assert.equal(result.status, 1)
  const callback = JSON.parse(result.stdout).findings.filter(
    ({ rule }) => rule === 'callback_target',
  )
  assert.equal(callback.length, 1)
  assert.deepEqual(callback[0].relatedRules, ['context_internal_call'])
  assert.equal(run('--strict=unknown').status, 2)
  assert.equal(run(input, '--strict=callback_target').status, 1)
})

test('distinguishes runtime forms from lexical aliases, patterns and types', () => {
  const findings = scanResolverSources(['scripts/fixtures/resolver-boundary/forms.ex'])
  assert.equal(findings.length, 7)
  assert.deepEqual(
    findings
      .filter(({ rule }) => rule === 'context_internal_call')
      .map(({ form, arity }) => [form, arity]),
    [
      ['pipeline', 2],
      ['apply', 0],
      ['call', 1],
    ],
  )
  assert.equal(findings.filter(({ rule }) => rule === 'persistence_access').length, 2)
  assert.equal(findings.filter(({ rule }) => rule === 'persistence_shape').length, 1)
  assert.equal(findings.filter(({ level }) => level === 'manual_review').length, 1)
  assert.ok(findings.every(({ line, column }) => line > 0 && column > 0))
})

test('fails closed for unreadable or malformed input', (t) => {
  const directory = mkdtempSync(join(tmpdir(), 'resolver-boundary-'))
  t.after(() => rmSync(directory, { recursive: true }))
  const malformed = join(directory, 'malformed.ex')
  writeFileSync(malformed, 'defmodule Broken do\n')

  for (const file of [malformed, join(directory, 'missing.ex')]) {
    const result = run(`--file=${file}`)
    assert.equal(result.status, 2)
    const report = JSON.parse(result.stdout)
    assert.equal(report.summary.errors, 1)
    assert.ok(report.error.includes(file))
  }
})

test('schema findings are stable and can be promoted rule by rule', () => {
  const schema = '--file=scripts/fixtures/resolver-boundary/forms.ex'
  const first = run(schema)
  assert.equal(first.status, 0)
  assert.equal(run(schema).stdout, first.stdout)
  const report = JSON.parse(first.stdout)
  assert.equal(report.files, 1)
  assert.equal(report.summary.errors, 0)
  assert.equal(run(schema, '--strict=persistence_access').status, 1)
  assert.equal(run(schema, '--strict=persistence_shape').status, 1)
})
