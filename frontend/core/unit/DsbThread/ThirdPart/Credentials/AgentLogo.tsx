import AntigravityLogo from '@groupher/icons/logos/Antigravity'
import ClaudeLogo from '@groupher/icons/logos/Claude'
import ClaudeCodeLogo from '@groupher/icons/logos/ClaudeCode'
import ClineLogo from '@groupher/icons/logos/Cline'
import CodexLogo from '@groupher/icons/logos/Codex'
import CursorLogo from '@groupher/icons/logos/Cursor'
import GeminiLogo from '@groupher/icons/logos/Gemini'
import GeminiCLILogo from '@groupher/icons/logos/GeminiCLI'
import GitHubCopilotLogo from '@groupher/icons/logos/GitHubCopilot'
import OpenAILogo from '@groupher/icons/logos/OpenAI'
import OpenCodeLogo from '@groupher/icons/logos/OpenCode'
import WindsurfLogo from '@groupher/icons/logos/Windsurf'
import Lock from '@groupher/icons/site/Lock'
import Terminal from '@groupher/icons/site/Terminal'
import { createElement } from 'react'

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
