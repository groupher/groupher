import * as Icon from '@groupher/icons/site'

import type { TFormatConfig } from './spec'
import { applyLinePrefix, applyOrderedList, applyWrap } from './utils'

export enum TAB {
  WRITE = 'write',
  PREVIEW = 'preview',
}

export const FORMAT_CONFIGS: TFormatConfig[] = [
  {
    label: 'H',
    hintKey: 'widgets.markdown_editor.toolbar.heading',
    action: (textarea, meta) => applyLinePrefix(textarea, '### ', meta.heading),
  },
  {
    label: <Icon.TextB className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.bold',
    action: (textarea, meta) => applyWrap(textarea, '**', '**', meta.bold),
  },
  {
    label: <Icon.TextItalic className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.italic',
    action: (textarea, meta) => applyWrap(textarea, '*', '*', meta.italic),
  },
  {
    label: <Icon.Quotes className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.quote',
    action: (textarea, meta) => applyLinePrefix(textarea, '> ', meta.quote),
  },
  {
    label: <Icon.Code className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.code',
    action: (textarea, meta) => applyWrap(textarea, '`', '`', meta.code),
  },
  {
    label: <Icon.Link className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.link',
    action: (textarea, meta) => {
      const { selectionStart, selectionEnd, value } = textarea
      const selected = value.slice(selectionStart, selectionEnd) || meta.linkText
      const url = 'https://'
      const markdown = `[${selected}](${url})`
      const next = `${value.slice(0, selectionStart)}${markdown}${value.slice(selectionEnd)}`
      const start = selectionStart + selected.length + 3
      const end = start + url.length

      return { value: next, start, end }
    },
  },
  {
    label: <Icon.ListBullets className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.lists',
    action: (textarea, meta) => applyLinePrefix(textarea, '- ', meta.listItem),
  },
  {
    label: <Icon.ListNumbers className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.ordered_list',
    action: (textarea, meta) => applyOrderedList(textarea, meta.listItem),
  },
  {
    label: <Icon.ListBullets className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.unordered_list',
    action: (textarea, meta) => applyLinePrefix(textarea, '- ', meta.listItem),
  },
  {
    label: <Icon.ListChecks className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.task_list',
    action: (textarea, meta) => applyLinePrefix(textarea, '- [ ] ', meta.taskItem),
  },
]
