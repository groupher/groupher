import assert from 'node:assert/strict'
import test from 'node:test'
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'

import {
  cmsNamingViolations,
  commandFiles,
  commandManifestFindings,
  facadeBoundaryFindings,
  facadeNamingFindings,
} from './check-cms-facade-boundary.mjs'

test('rejects persistence, effects, and shared command construction in facades', () => {
  const source = `
    alias GroupherServer.Repo
    Repo.transaction(fn)
    Req.get(url)
    %CMS.Command{action: :update}
  `

  assert.equal(facadeBoundaryFindings(source).length, 5)
})

test('ignores historical boundary wording in moduledoc comments', () => {
  const source = `
    # Repo / external boundary
    def update(attrs), do: CMS.Articles.Commands.Update.execute(attrs)
  `

  assert.deepEqual(facadeBoundaryFindings(source), [])
})

test('requires the current Docs, Review and Ticket concrete command manifest', () => {
  assert.deepEqual(commandManifestFindings(), [])
})

test('rejects get_ on public CMS facade functions, delegates and macros', () => {
  const source = [
    '  def get_doc_cover, do: nil',
    '  defdelegate get_doc_import_job(ref), to: Import',
    '  defmacro get_press_config(), do: nil',
  ].join('\n')

  assert.deepEqual(
    facadeNamingFindings(source).map(({ line, source }) => [line, source]),
    [[1, 'get_doc_cover'], [2, 'get_doc_import_job'], [3, 'get_press_config']],
  )
})

test('allows role-specific names, underlying targets and documentation examples', () => {
  const source = `
    @doc """
      def get_doc_cover(community), do: ...
    """
    # def get_press_config(), do: nil
    defdelegate press_config(), to: Press, as: :get_config
    def front_desk_comment(path), do: FrontDesk.comment(path)
    defp get_cached_entry(key), do: Cache.read(key)
  `

  assert.deepEqual(facadeNamingFindings(source), [])
})

test('rejects a Ticket command replaced by a pipeline import without execute', () => {
  const root = mkdtempSync(path.join(tmpdir(), 'cms-command-manifest-'))
  try {
    for (const file of commandFiles) {
      const target = path.join(root, file)
      mkdirSync(path.dirname(target), { recursive: true })
      writeFileSync(target, 'def execute(community, args) do\nend\n')
    }
    const file = commandFiles.find((entry) => entry.startsWith('tickets/'))
    writeFileSync(path.join(root, file), 'use GroupherServer.CommandPipeline\n')
    assert.deepEqual(commandManifestFindings(root), [
      { file, message: 'concrete command must expose execute/...' },
    ])
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('scans nested CMS modules for public get_ definitions', () => {
  const root = mkdtempSync(path.join(tmpdir(), 'cms-nested-naming-'))
  try {
    const target = path.join(root, 'tickets', 'content.ex')
    mkdirSync(path.dirname(target), { recursive: true })
    writeFileSync(target, 'defmodule Nested do\n  def get_workspace(article), do: article\nend\n')

    assert.deepEqual(
      cmsNamingViolations(root).map(({ file, line, source }) => [file, line, source]),
      [['tickets/content.ex', 2, 'get_workspace']],
    )
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('rejects load_ on facades and both generic prefixes inside Passport', () => {
  const source = [
    'defdelegate load_scope(actor), to: Store',
    'defp load_member(actor), do: actor',
    'defmacrop get_action(), do: nil',
    'def community_scope(actor), do: Repo.get_by(User, id: actor.id)',
    '# def load_example(), do: nil',
  ].join('\n')
  assert.deepEqual(facadeNamingFindings(source).map(item => item.source), ['load_scope'])
  assert.deepEqual(
    facadeNamingFindings(source, { passport: true }).map(item => item.source),
    ['load_scope', 'load_member', 'get_action'],
  )
})
