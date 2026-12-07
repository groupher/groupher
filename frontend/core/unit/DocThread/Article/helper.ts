import type { Value } from 'platejs'

const fallbackValue = (text?: string | null): Value => [
  {
    type: 'p',
    children: [{ text: text || 'No content' }],
  },
]

/** Parses doc value into the canonical frontend shared representation. */
export const parseDocValue = (json?: string | null, fallback?: string | null): Value => {
  if (!json) return fallbackValue(fallback)

  try {
    const value = JSON.parse(json)
    return Array.isArray(value) ? (value as Value) : fallbackValue(fallback)
  } catch {
    return fallbackValue(fallback)
  }
}
