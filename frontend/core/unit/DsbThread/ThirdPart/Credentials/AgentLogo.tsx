import { createElement } from 'react'

import Lock from '~/icons/Lock'
import AntigravityLogo from '~/icons/logos/ai/Antigravity'
import ClaudeLogo from '~/icons/logos/ai/Claude'
import ClaudeCodeLogo from '~/icons/logos/ai/ClaudeCode'
import ClineLogo from '~/icons/logos/ai/Cline'
import CodexLogo from '~/icons/logos/ai/Codex'
import CursorLogo from '~/icons/logos/ai/Cursor'
import GeminiLogo from '~/icons/logos/ai/Gemini'
import GeminiCLILogo from '~/icons/logos/ai/GeminiCLI'
import GitHubCopilotLogo from '~/icons/logos/ai/GitHubCopilot'
import OpenAILogo from '~/icons/logos/ai/OpenAI'
import OpenCodeLogo from '~/icons/logos/ai/OpenCode'
import WindsurfLogo from '~/icons/logos/ai/Windsurf'
import Terminal from '~/icons/Terminal'

import useSalon from './salon/mcp'
import type { Credential } from './spec'

// 仅匹配已知客户端全名。
const logos = new Map([
  ['codex', CodexLogo],
  ['codex cli', CodexLogo],
  ['openai codex', CodexLogo],
  ['opencode', OpenCodeLogo],
  ['opencode cli', OpenCodeLogo],
  ['claude', ClaudeLogo],
  ['claude desktop', ClaudeLogo],
  ['claude code', ClaudeCodeLogo],
  ['cursor', CursorLogo],
  ['cursor ide', CursorLogo],
  ['gemini', GeminiLogo],
  ['gemini cli', GeminiCLILogo],
  ['github copilot', GitHubCopilotLogo],
  ['github copilot cli', GitHubCopilotLogo],
  ['chatgpt', OpenAILogo],
  ['cline', ClineLogo],
  ['windsurf', WindsurfLogo],
  ['antigravity', AntigravityLogo],
  ['google antigravity', AntigravityLogo],
])
export default function AgentLogo({ name, type }: Pick<Credential, 'name' | 'type'>) {
  const s = useSalon()
  const oauth = type === 'OAUTH'
  const Logo = oauth && logos.get(name.trim().toLowerCase())
  const Icon = oauth ? Terminal : Lock
  return Logo ? (
    <span className={s.brand}>
      {createElement(Logo, { 'aria-hidden': true, className: s.brandIcon })}
    </span>
  ) : (
    <span className={s.client}>
      <Icon aria-hidden className={s.icon} />
    </span>
  )
}
