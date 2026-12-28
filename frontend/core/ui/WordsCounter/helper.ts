import sanitizeHtml from 'sanitize-html'

const countChinese = (str: string): number => {
  const m = str.match(/[\u4e00-\u9fff\uf900-\ufaff]/g)
  return !m ? 0 : m.length
}

const countLatinWords = (str: string): number => {
  return str.split(/\b\W+\b/).length
}

const sanitizeText = (text: string): string => {
  return sanitizeHtml(text, {
    allowedTags: [],
    allowedAttributes: {},
  })
}

const parsePureTextForParagraph = ({ text }): string => {
  return sanitizeText(text)
}

const parsePureTextForList = ({ items }): string => {
  let preText = ''

  for (let i = 0; i < items.length; i += 1) {
    preText = preText.concat(sanitizeText(items[i].text))
  }
  return preText
}

/**
 * extract sanitized texts from editor papare for count
 */
const extractWords = (body: string): string => {
  let parsed: unknown
  try {
    parsed = JSON.parse(body)
    if (Array.isArray(parsed)) {
      const text = (node: unknown): string => {
        if (!node || typeof node !== 'object') return ''
        if ('text' in node && typeof node.text === 'string') return node.text
        return 'children' in node && Array.isArray(node.children)
          ? node.children.map(text).join('')
          : ''
      }
      return parsed.map(text).join(' ').trim()
    }
  } catch {
    return ''
  }
  if (
    !parsed ||
    typeof parsed !== 'object' ||
    !('blocks' in parsed) ||
    !Array.isArray(parsed.blocks)
  )
    return ''
  const blocks = parsed.blocks
  let pureText = ''

  for (let i = 0; i < blocks.length; i += 1) {
    const block = blocks[i]
    if (!block || typeof block !== 'object') continue

    const { type, data } = block as { data?: unknown; type?: unknown }

    if (type === 'list' && data && typeof data === 'object' && 'items' in data) {
      pureText = pureText.concat(parsePureTextForList(data))
    }

    if (type === 'paragraph' && data && typeof data === 'object' && 'text' in data) {
      // extractParagraph
      pureText = pureText.concat(parsePureTextForParagraph(data))
    }
  }

  return pureText
}

/**
 * Counts editor body text using CJK characters plus latin word tokens.
 *
 * The editor payload can contain HTML, so text is sanitized before counting to
 * keep formatting tags out of article length metrics.
 */
export const countWords = (body: string): number => {
  const str = extractWords(body)
  if (str.length === 0) return 0

  return countChinese(str) + countLatinWords(str)
}

/** Reports whether words count valid at the frontend shared boundary. */
export const isWordsCountValid = (body: string, min: number, max: number): boolean => {
  const count = countWords(body)
  return count >= min && count <= max
}
