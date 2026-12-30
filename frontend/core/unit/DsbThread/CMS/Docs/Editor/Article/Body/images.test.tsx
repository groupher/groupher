import type { TRichEditorValue } from '@groupher/rich-editor'
import { fireEvent, render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import Editor from './Editor'
import Image from './Image'
import { imageUrl, splitBody, type TImageScope } from './images'
import StaticBody from './StaticBody'

vi.mock('~/unit/RichEditor', () => ({
  default: ({
    defaultValue,
    onChange,
  }: {
    defaultValue: TRichEditorValue
    onChange: (v: TRichEditorValue) => void
  }) => (
    <button type='button' onClick={() => onChange([{ type: 'p', children: [{ text: '编辑后' }] }])}>
      {defaultValue[0].children[0].text as string}
    </button>
  ),
}))
vi.mock('~/unit/RichEditor/Static', () => ({
  default: ({ value }: { value: TRichEditorValue }) => (
    <span>{value[0].children[0].text as string}</span>
  ),
}))

const image = {
  type: 'img',
  assetPublicRef: 'asset_diagram',
  children: [{ text: '' }],
  id: 'img-1',
}
const paragraph = (text: string) => ({ type: 'p', children: [{ text }] })
const scope: TImageScope = {
  source: 'workingCopy',
  community: 'home',
  collectionId: 'docs',
  articleId: 'doc',
  workingCopyId: 'copy',
}

describe('Docs 图片节点', () => {
  it('按版本生成同源请求，缺少范围不请求原图', () => {
    const url = imageUrl(image.assetPublicRef, scope)
    expect(url).toBe(
      '/api/docs/assets/asset_diagram?articleId=doc&community=home&collectionId=docs&workingCopyId=copy',
    )
    expect(
      imageUrl('asset_diagram', { ...scope, source: 'snapshot', snapshotId: 'snap' }),
    ).toContain('snapshotId=snap')
    expect(imageUrl('asset_diagram', { ...scope, source: 'public' })).not.toContain(
      'workingCopyId=',
    )
    expect(imageUrl('asset_diagram', { ...scope, workingCopyId: '' })).toBeNull()
    expect(imageUrl('asset_diagram')).toBeNull()
    expect(imageUrl('asset_diagram/../secret', scope)).toBeNull()
  })

  it('未授权读取失败后显示状态且不尝试公共原图地址', () => {
    const view = render(<Image assetPublicRef={image.assetPublicRef} />)
    expect(screen.queryByRole('img')).toBeNull()
    view.rerender(<Image assetPublicRef={image.assetPublicRef} scope={scope} />)
    fireEvent.error(screen.getByRole('img'))
    expect(screen.getByRole('status')).toHaveTextContent('图片不可用')
    expect(screen.queryByRole('img')).toBeNull()
  })

  it('前后两段连续编辑保留图片位置、身份和重复引用', () => {
    const second = { ...structuredClone(image), id: 'img-2' }
    const value = [paragraph('开头'), image, paragraph('结尾'), second]
    const onChange = vi.fn()
    render(<Editor value={value} imageScope={scope} onChange={onChange} />)
    fireEvent.click(screen.getByText('开头'))
    fireEvent.click(screen.getByText('结尾'))
    expect(onChange).toHaveBeenLastCalledWith([
      paragraph('编辑后'),
      image,
      paragraph('编辑后'),
      second,
    ])
    expect(screen.getAllByRole('img')).toHaveLength(2)
  })

  it('仅图片正文不会生成额外空白段落', () => {
    const onChange = vi.fn()
    render(<Editor value={[image]} imageScope={scope} onChange={onChange} />)
    expect(screen.getByRole('img')).toBeInTheDocument()
    expect(screen.queryByRole('button')).toBeNull()
    expect(onChange).not.toHaveBeenCalled()
  })

  it('公开静态正文按原顺序呈现图片及文字', async () => {
    const view = render(
      <StaticBody
        value={[paragraph('开头'), image, paragraph('结尾')]}
        imageScope={{ ...scope, source: 'public' }}
      />,
    )
    await screen.findByText('开头')
    expect(Array.from(view.container.children).map((el) => el.tagName)).toEqual([
      'SPAN',
      'IMG',
      'SPAN',
    ])
    expect(screen.getByRole('img').getAttribute('src')).not.toContain('workingCopyId')
  })

  it('不把无法保真的图片传给编辑器或保存', () => {
    const onChange = vi.fn()
    const bad = { ...image, url: 'https://example.org' }
    expect(splitBody([bad])).toBeNull()
    expect(splitBody([{ type: 'p', children: [image] }])).toBeNull()
    render(<Editor value={[bad]} imageScope={scope} onChange={onChange} />)
    expect(screen.getByRole('alert')).toHaveTextContent('无法安全编辑')
    expect(screen.queryByRole('img')).toBeNull()
    expect(onChange).not.toHaveBeenCalled()
  })
})
