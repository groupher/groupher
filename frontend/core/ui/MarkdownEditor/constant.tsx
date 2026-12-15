import CodePhosphorSVG from '@groupher/icons/site/Code'
import LinkSVG from '@groupher/icons/site/Link'
import ListSVG from '@groupher/icons/site/ListBullets'
import ListBulletsSVG from '@groupher/icons/site/ListBullets'
import ListChecksSVG from '@groupher/icons/site/ListChecks'
import ListNumbersSVG from '@groupher/icons/site/ListNumbers'
import QuotesSVG from '@groupher/icons/site/Quotes'
import TextBSVG from '@groupher/icons/site/TextB'
import TextItalicSVG from '@groupher/icons/site/TextItalic'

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
    label: <TextBSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.bold',
    action: (textarea, meta) => applyWrap(textarea, '**', '**', meta.bold),
  },
  {
    label: <TextItalicSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.italic',
    action: (textarea, meta) => applyWrap(textarea, '*', '*', meta.italic),
  },
  {
    label: <QuotesSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.quote',
    action: (textarea, meta) => applyLinePrefix(textarea, '> ', meta.quote),
  },
  {
    label: <CodePhosphorSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.code',
    action: (textarea, meta) => applyWrap(textarea, '`', '`', meta.code),
  },
  {
    label: <LinkSVG className='size-4 fill-current' />,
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
    label: <ListSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.lists',
    action: (textarea, meta) => applyLinePrefix(textarea, '- ', meta.listItem),
  },
  {
    label: <ListNumbersSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.ordered_list',
    action: (textarea, meta) => applyOrderedList(textarea, meta.listItem),
  },
  {
    label: <ListBulletsSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.unordered_list',
    action: (textarea, meta) => applyLinePrefix(textarea, '- ', meta.listItem),
  },
  {
    label: <ListChecksSVG className='size-4 fill-current' />,
    hintKey: 'widgets.markdown_editor.toolbar.task_list',
    action: (textarea, meta) => applyLinePrefix(textarea, '- [ ] ', meta.taskItem),
  },
]
