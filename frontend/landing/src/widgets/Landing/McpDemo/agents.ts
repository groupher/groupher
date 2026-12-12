import claude from './icons/claude.svg?url'
import codex from './icons/codex.svg?url'
import cursor from './icons/cursor.svg?url'
import deepseek from './icons/deepseek.svg?url'
import gemini from './icons/gemini.svg?url'
import kimi from './icons/kimi.svg?url'
import minimax from './icons/minimax.svg?url'
import chatgpt from './icons/openai.svg?url'

export const examples = {
  read: { channel: 'posts', tool: 'search_posts' },
  write: { channel: 'posts', tool: 'create_post' },
  log: { channel: 'log', tool: 'create_changelog' },
  docs: { channel: 'docs', tool: 'update_doc' },
  board: { channel: 'board', tool: 'move_task' },
} as const
export type Example = keyof typeof examples
export type Channel = (typeof examples)[Example]['channel']

export const agents = [
  { name: 'Claude', icon: claude, color: '#e28a69', example: 'read' },
  { name: 'ChatGPT', icon: chatgpt, color: '#82dbbf', example: 'write' },
  { name: 'Cursor', icon: cursor, color: '#e2dfd8', example: 'log' },
  { name: 'Codex', icon: codex, color: '#8ec5ff', example: 'docs' },
  { name: 'Gemini', icon: gemini, color: '#b6a1ff', example: 'board' },
  { name: 'DeepSeek', icon: deepseek, color: '#7193ff', example: 'read' },
  { name: 'Kimi', icon: kimi, color: '#599fff', example: 'docs' },
  { name: 'MiniMax', icon: minimax, color: '#ff809b', example: 'write' },
] as const
export type Agent = (typeof agents)[number]
