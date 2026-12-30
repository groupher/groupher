import type { Page } from '@playwright/test'

import {
  CreateDocsWorkspaceNodeDocument,
  DocsCollectionsDocument,
  DocsWorkspaceTreeDocument,
} from '../../../core/lib/graphql/generated/graphql'
import { visitSignedIn } from '../../fixtures/account-menu'
import { updateDashboard } from '../../fixtures/dashboard'
import { expect, test } from '../../fixtures/users'

function waitForWorkspaceUpdate(page: Page, nodeId: string) {
  return page.waitForResponse((response) => {
    if (new URL(response.url()).pathname !== '/graphql' || response.request().method() !== 'POST') {
      return false
    }

    const body = response.request().postDataJSON()
    return body?.query?.includes('UpdateDocsWorkspaceNode') && body.variables?.nodeId === nodeId
  })
}

test(
  'a docs owner can rename a tab and save a cross-library pin icon',
  { annotation: { type: 'e2e-key', description: 'workspace.docs-marker.update' } },
  async ({ users, sites }) => {
    const owner = await users.open('owner')
    const community = users.community
    const portal = `${sites.workspace}/${community}/doc/editor`
    const tabTitle = 'Project guides'
    const renamedTab = 'Team guides'
    const pinTitle = 'Project reference'

    await visitSignedIn(owner, portal)
    const { docsCollections } = await updateDashboard(owner, DocsCollectionsDocument, { community })
    const collectionId = docsCollections.defaultCollectionId
    expect(collectionId).toBeTruthy()
    const { docsWorkspaceTree } = await updateDashboard(owner, DocsWorkspaceTreeDocument, {
      community,
      collectionId,
    })
    const { createDocsWorkspaceNode: tab } = await updateDashboard(
      owner,
      CreateDocsWorkspaceNodeDocument,
      {
        community,
        collectionId,
        treeRevision: docsWorkspaceTree.treeRevision,
        input: { type: 'TAB', title: tabTitle },
      },
    )
    const { createDocsWorkspaceNode: pin } = await updateDashboard(
      owner,
      CreateDocsWorkspaceNodeDocument,
      {
        community,
        collectionId,
        treeRevision: tab.treeRevision,
        parentNodeId: tab.nodeId,
        input: {
          type: 'PIN',
          title: pinTitle,
          href: 'https://example.com/reference',
          marker: {
            type: 'ICON',
            provider: 'phosphor',
            name: 'star',
            src: '/icons/phosphor/star.svg',
          },
        },
      },
    )

    await owner.reload()
    const tabs = owner.locator('[aria-label="Docs tabs"]')
    await tabs.getByRole('button', { name: tabTitle, exact: true }).click()
    const manage = tabs.getByRole('button', { name: /^(Manage tabs|管理 Tabs)$/ })
    await expect(manage.locator('svg').filter({ has: owner.locator('path') })).toBeVisible()
    await manage.click()
    const close = owner.getByRole('button', { name: /^(Close tab settings|关闭 Tab 设置)$/ })
    await expect(close).toBeVisible()

    const rename = /^(Rename tab|重命名 Tab): Project guides$/
    await owner.getByRole('button', { name: rename }).click()
    const title = owner.getByRole('textbox', { name: rename })
    await title.fill(renamedTab)
    const renameSaved = waitForWorkspaceUpdate(owner, tab.nodeId)
    await title.press('Enter')
    const renameResponse = await renameSaved
    expect(renameResponse.ok()).toBe(true)
    const renamePayload = await renameResponse.json()
    expect(renamePayload.errors).toBeUndefined()
    expect(renamePayload).toMatchObject({
      data: { updateDocsWorkspaceNode: { treeRevision: pin.treeRevision + 1 } },
    })
    await close.click()
    await expect(close).toBeHidden()

    const pins = owner.getByRole('region', { name: 'Pins' })
    const pinLink = pins.getByRole('link', { name: pinTitle, exact: true })
    const pinTrigger = pinLink.locator('..').getByTestId('marker-picker').getByRole('button')
    const pinMask = pinTrigger.getByTestId('icon-hub').locator('span')
    await expect(pinLink).toBeVisible()
    await expect(pinMask).toHaveCSS('mask-image', /\/icons\/phosphor\/star\.svg/)
    await expect
      .poll(() =>
        owner.evaluate(
          () =>
            performance.getEntriesByName(new URL('/icons/manifest.json', location.href).href)
              .length,
        ),
      )
      .toBe(0)
    const directoryRequest = owner.waitForResponse(
      (response) => new URL(response.url()).pathname === '/icons/manifest.json',
    )
    await pinTrigger.click()
    const directory = await directoryRequest
    expect(directory.ok()).toBe(true)
    const { lucide: lucideDirectory } = await directory.json()
    expect(lucideDirectory.sprite).toMatch(/^\/lucide\.sprite\.[a-f0-9]{64}\.svg$/)
    // The browser omits picker control names inside this Tooltip.
    const picker = owner.getByRole('tooltip').filter({
      has: owner.locator('[role="tab"][aria-label="Lucide"]'),
    })
    const lucide = picker.locator('[role="tab"][aria-label="Lucide"]')
    await lucide.click()
    await expect(lucide).toHaveAttribute('aria-selected', 'true')
    await picker.getByPlaceholder(/^(search|搜索内容)$/i).fill('bookmark')
    const bookmark = picker.locator('button').filter({
      has: owner.locator(`use[href="/icons${lucideDirectory.sprite}#lucide-bookmark"]`),
    })
    const markerSaved = waitForWorkspaceUpdate(owner, pin.nodeId)
    await bookmark.click()
    const markerResponse = await markerSaved
    expect(markerResponse.ok()).toBe(true)
    const markerPayload = await markerResponse.json()
    expect(markerPayload.errors).toBeUndefined()
    expect(markerPayload).toMatchObject({
      data: { updateDocsWorkspaceNode: { treeRevision: pin.treeRevision + 2 } },
    })

    await owner.reload()
    await tabs.getByRole('button', { name: renamedTab, exact: true }).click()
    await expect(pinLink).toBeVisible()
    await expect(pinMask).toHaveCSS('mask-image', /\/icons\/lucide\/bookmark\.svg/)
    const savedTree = await updateDashboard(owner, DocsWorkspaceTreeDocument, {
      community,
      collectionId,
    })
    expect(savedTree.docsWorkspaceTree.nodes).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ nodeId: tab.nodeId, title: renamedTab }),
        expect.objectContaining({
          nodeId: pin.nodeId,
          marker: expect.objectContaining({
            provider: 'lucide',
            name: 'bookmark',
            src: '/icons/lucide/bookmark.svg',
          }),
        }),
      ]),
    )
  },
)
