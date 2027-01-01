import { render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import Editor from './Editor'
import Preview from './Preview'
import StaticBody from './StaticBody'

vi.mock('~/hooks/useTwBelt', () => ({
  default: () => ({ cn: () => '', fg: () => '', bg: () => '', br: () => '', primary: () => '' }),
}))

const value = [
  { type: 'p', children: [{ text: '开始说明' }] },
  { type: 'img', assetPublicRef: 'asset_diagram', children: [{ text: '' }] },
  { type: 'p', children: [{ text: '结束说明' }] },
]

describe('Docs 图片与真实 Plate 组件', () => {
  it('两段文字独立挂载，原位置的图片不进入文字编解码器', async () => {
    const view = render(
      <Editor
        value={value}
        imageScope={{
          source: 'workingCopy',
          community: 'home',
          collectionId: 'docs',
          articleId: 'doc',
          workingCopyId: 'copy',
        }}
        onChange={vi.fn()}
      />,
    )
    await screen.findByText('开始说明')
    expect(screen.getByText('结束说明')).toBeInTheDocument()
    expect(view.container.querySelectorAll('[contenteditable=true]')).toHaveLength(2)
    expect(screen.getByRole('img')).toHaveAttribute(
      'src',
      expect.stringContaining('workingCopyId=copy'),
    )
  })

  it('队列和草稿预览使用版本绑定的图片', async () => {
    render(
      <Preview
        value={value}
        imageScope={{
          source: 'snapshot',
          community: 'home',
          collectionId: 'docs',
          articleId: 'doc',
          snapshotId: 'snap',
        }}
      />,
    )
    await screen.findByText('开始说明')
    expect(screen.getByRole('img')).toHaveAttribute(
      'src',
      expect.stringContaining('snapshotId=snap'),
    )
  })

  it('静态渲染保留图片与正文顺序', async () => {
    const view = render(
      <StaticBody
        value={value}
        imageScope={{ source: 'public', community: 'home', collectionId: 'docs', articleId: 'doc' }}
      />,
    )
    await screen.findByText('开始说明')
    expect(view.container.children).toHaveLength(3)
    expect(view.container.children[0]).toHaveTextContent('开始说明')
    expect(view.container.children[1]).toBe(screen.getByRole('img'))
    expect(screen.getByRole('img').getAttribute('src')).not.toContain('workingCopyId')
    expect(view.container.children[2]).toHaveTextContent('结束说明')
    expect(screen.getByText('结束说明')).toBeInTheDocument()
  })
})
