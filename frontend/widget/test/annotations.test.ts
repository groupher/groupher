import { beforeEach, describe, expect, it } from 'vitest'

import { annotationMatches, normalizePageContext } from '../src/annotations/context'
import { findAnnotationElement } from '../src/annotations/dom'
import { expandRect, normalizeRect, toleranceBreached } from '../src/annotations/geometry'
import { DraftStore } from '../src/annotations/storage'
import type { Annotation, PageContext } from '../src/annotations/types'
import { sendPost } from '../src/api/send-post'

const context: PageContext = {
  pageKey: 'shop/cart',
  businessObjectKey: 'order:1001',
}

function annotation(overrides: Partial<Annotation> = {}): Annotation {
  return {
    id: 'ann_test',
    schemaVersion: 1,
    draftId: 'draft',
    author: { id: 'me', name: '我', initials: '我', color: '#000' },
    type: 'element',
    note: '',
    createdAt: '2026-01-01T00:00:00.000Z',
    identity: {
      origin: 'http://localhost:3000',
      pageKey: context.pageKey,
      businessObjectKey: context.businessObjectKey,
    },
    target: { name: 'button', text: 'button', selector: '[data-testid="one"]' },
    viewport: { left: 10, top: 10, width: 20, height: 20 },
    scroll: { x: 0, y: 0 },
    devicePixelRatio: 1,
    screenshot: { status: 'ok' },
    ...overrides,
  } as Annotation
}

beforeEach(() => {
  document.body.innerHTML = ''
})

describe('page context', () => {
  it('requires a page key for every identity update', () => {
    expect(normalizePageContext({ businessObjectKey: 'order:1' }).context).toBeNull()
    expect(normalizePageContext({ pageKey: 'shop/cart' }).context).toEqual({ pageKey: 'shop/cart' })
  })

  it('allows a title/url update to clear identity', () => {
    expect(normalizePageContext({ title: '购物车' }).context).toEqual({ title: '购物车' })
  })

  it('rejects non-http urls', () => {
    expect(normalizePageContext({ title: 'x', url: 'javascript:alert(1)' }).context).toBeNull()
  })
})

describe('annotation identity', () => {
  it('matches every identity key exactly', () => {
    expect(annotationMatches(annotation(), context, 'http://localhost:3000')).toBe(true)
    expect(
      annotationMatches(
        annotation(),
        { ...context, businessObjectKey: 'order:1002' },
        'http://localhost:3000',
      ),
    ).toBe(false)
    expect(annotationMatches(annotation(), context, 'http://127.0.0.1')).toBe(false)
  })

  it('does not match when the host drops an identity key', () => {
    expect(annotationMatches(annotation(), { pageKey: 'shop/cart' }, 'http://localhost:3000')).toBe(
      false,
    )
  })
})

describe('target resolution', () => {
  it('requires a unique target selector', () => {
    document.body.innerHTML = `
      <article data-groupher-object-key="order:1001">
        <button class="action">A</button>
        <button class="action">B</button>
      </article>
    `
    const item = annotation({
      target: { name: 'button', text: 'button', selector: '.action' },
    })
    expect(findAnnotationElement(item)).toBeNull()
  })

  it('resolves a unique target inside its business object', () => {
    document.body.innerHTML = `
      <article data-groupher-object-key="order:1001"><button data-testid="one">A</button></article>
      <article data-groupher-object-key="order:1002"><button data-testid="one">B</button></article>
    `
    const item = annotation()
    expect(findAnnotationElement(item)?.textContent).toBe('A')
  })
})

describe('geometry', () => {
  it('expands and normalizes a region', () => {
    const outer = expandRect({ left: 10, top: 10, width: 20, height: 20 }, 8)
    expect(outer).toEqual({ left: 2, top: 2, width: 36, height: 36 })
    expect(
      normalizeRect(
        { left: 10, top: 10, width: 20, height: 20 },
        { left: 0, top: 0, width: 40, height: 40 },
      ),
    ).toEqual({
      x: 0.25,
      y: 0.25,
      width: 0.5,
      height: 0.5,
    })
  })

  it('uses eight pixels or twenty percent, whichever is larger', () => {
    expect(toleranceBreached(40, 48)).toBe(false)
    expect(toleranceBreached(40, 49)).toBe(true)
    expect(toleranceBreached(144, 172)).toBe(false)
    expect(toleranceBreached(144, 173)).toBe(true)
  })
})

describe('draft isolation', () => {
  it('rejects a pending upload when the preview no longer contains the original screenshot', async () => {
    const store = new DraftStore('w_retry')
    const draft = store.draft
    draft.body = 'A sensitive screenshot'
    draft.annotations = [annotation({ screenshot: { status: 'removed' } })]
    draft.pendingPost = {
      commandId: 'cmd',
      partitionKey: 'author',
      category: draft.category,
      body: draft.body,
      path: '/',
      marks: [{ item: annotation(), imageUploadRef: 'unredacted', thumbnailUploadRef: 'thumb' }],
    }
    await expect(sendPost(new URL('https://example.com'), store)).rejects.toThrow('已停止重试')
  })

  it('keeps different widget and user identities in different keys', () => {
    const first = new DraftStore('w_first', 'user-a')
    const second = new DraftStore('w_second', 'user-b')
    expect(first.draft.key).toContain('w_first')
    expect(first.draft.key).toContain('user-a')
    expect(second.draft.key).toContain('w_second')
    expect(second.draft.key).toContain('user-b')
    expect(first.draft.key).not.toBe(second.draft.key)
  })
})
