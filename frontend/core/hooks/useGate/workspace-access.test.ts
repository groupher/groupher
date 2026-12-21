import { GATE_ACTION as A, type TGateAction } from '@groupher/contracts/gate'
import { describe, expect, it } from 'vitest'

import { WORKSPACE_PERSONAL_ENTRIES, WORKSPACE_PLANNED_ENTRIES } from '~/const/workspace'

import {
  accessibleWorkspaceThreadEntry,
  canAccessWorkspacePath,
  defaultWorkspacePath,
} from './workspace-access'

const gate = (permissions: readonly TGateAction[] = [], member = true) => ({
  isRoot: false,
  isLord: false,
  isMember: member,
  can: (action: TGateAction) => permissions.includes(action),
})

describe('Workspace admission', () => {
  it('admits planned entries only for existing Workspace access without changing the default', () => {
    const entries = [...WORKSPACE_PERSONAL_ENTRIES, ...WORKSPACE_PLANNED_ENTRIES]
    const viewer = gate([A.POST_PIN])
    for (const { section } of entries) {
      expect(canAccessWorkspacePath(section, 'home', viewer)).toBe(true)
      expect(canAccessWorkspacePath(section, 'home', gate([], false))).toBe(false)
      expect(canAccessWorkspacePath(`${section}/unknown`, 'home', viewer)).toBe(false)
    }
    expect(defaultWorkspacePath('home', viewer)).toBe('post/content')
  })

  it('keeps independent Monitor source access and defaults to the Monitoring entry', () => {
    const viewer = gate([A.MCP_COMMUNITY_READ])
    expect(defaultWorkspacePath('home', viewer)).toBe('monitoring')
    expect(canAccessWorkspacePath('monitoring/mcp', 'home', viewer)).toBe(true)
    expect(canAccessWorkspacePath('monitoring/logs', 'home', viewer)).toBe(false)
    expect(canAccessWorkspacePath('monitoring/api', 'home', viewer)).toBe(false)
  })

  it('defaults a config-only administrator to Settings and denies protected content', () => {
    const viewer = gate([A.DASHBOARD_THEME_UPDATE])
    expect(defaultWorkspacePath('home', viewer)).toBe('settings')
    expect(canAccessWorkspacePath('appearance/theme', 'home', viewer)).toBe(true)
    expect(canAccessWorkspacePath('kanban/content', 'home', viewer)).toBe(false)
    expect(canAccessWorkspacePath('post/content', 'home', viewer)).toBe(false)
  })

  it('keeps Post-only canonical admin members out of generic Settings', () => {
    const viewer = gate([A.POST_PIN], true)
    expect(defaultWorkspacePath('home', viewer)).toBe('post/content')
    expect(canAccessWorkspacePath('settings', 'home', viewer)).toBe(false)
    expect(canAccessWorkspacePath('post/layout', 'home', viewer)).toBe(false)
    expect(canAccessWorkspacePath('appearance/theme', 'home', viewer)).toBe(false)
  })

  it('sends a Docs Import-only member directly to the permitted import page', () => {
    const viewer = gate([A.DOC_IMPORT])
    expect(defaultWorkspacePath('home', viewer)).toBe('doc/import')
    expect(accessibleWorkspaceThreadEntry('doc', 'home', viewer)).toBe('doc/import')
    expect(canAccessWorkspacePath('doc/cover', 'home', viewer)).toBe(false)
    expect(canAccessWorkspacePath('doc/editor', 'home', viewer)).toBe(false)
  })

  it('routes a queue-preview-only member to Docs Cover and does not grant Review Queue', () => {
    const viewer = gate([A.DOC_QUEUE_PREVIEW])
    expect(defaultWorkspacePath('home', viewer)).toBe('doc/cover')
    expect(canAccessWorkspacePath('review-queue', 'home', viewer)).toBe(false)
    expect(canAccessWorkspacePath('review-queue', 'home', gate([A.DOC_QUEUE_APPROVE]))).toBe(false)
  })

  it('denies ordinary viewers and uses a specific trash permission as a valid default', () => {
    expect(defaultWorkspacePath('home', gate([], false))).toBeUndefined()
    expect(defaultWorkspacePath('home', gate([A.COMMUNITY_ARTICLE_TRASH_READ]))).toBe('post/trash')
  })
})
