import { GATE_ACTION as A, type TGateAction } from '@groupher/contracts/gate'
import { describe, expect, it } from 'vitest'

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
  it('allows Favorites and Import & Export only for admitted Home and CMS users', () => {
    const post = gate([A.POST_PIN])
    const analytics = gate([A.ANALYSIS_WEB_READ])
    expect(canAccessWorkspacePath('import-export', 'home', post)).toBe(true)
    expect(canAccessWorkspacePath('favorites', 'home', post)).toBe(false)
    expect(canAccessWorkspacePath('favorites', 'home', analytics)).toBe(true)
    expect(canAccessWorkspacePath('import-export', 'home', analytics)).toBe(false)
    expect(defaultWorkspacePath('home', post)).toBe('post/content')
    expect(canAccessWorkspacePath('favorites', 'home', gate([]))).toBe(false)
    expect(canAccessWorkspacePath('inbox', 'home', post)).toBe(false)
  })

  it('keeps review-only access in Home', () => {
    const review = gate([A.REVIEW_READ])
    expect(defaultWorkspacePath('home', review)).toBe('review')
    expect(canAccessWorkspacePath('cms', 'home', review)).toBe(false)
    expect(canAccessWorkspacePath('settings', 'home', review)).toBe(false)
  })

  it('admits Activity independently from Analytics and Monitoring', () => {
    const audit = gate([A.AUDIT_READ])
    expect(defaultWorkspacePath('home', audit)).toBe('activity')
    expect(canAccessWorkspacePath('activity', 'home', audit)).toBe(true)
    expect(canAccessWorkspacePath('analysis', 'home', audit)).toBe(false)
    expect(canAccessWorkspacePath('monitoring', 'home', audit)).toBe(false)
    expect(canAccessWorkspacePath('activity', 'home', gate([A.ANALYSIS_WEB_READ]))).toBe(false)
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
