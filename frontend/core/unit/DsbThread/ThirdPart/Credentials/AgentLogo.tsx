import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'
import { createElement } from 'react'

import useSalon from './salon/mcp'
import type { Credential } from './spec'

// 仅匹配已知客户端全名。
const logos = new Map([
  ['codex', Logo.Codex],
  ['codex cli', Logo.Codex],
  ['openai codex', Logo.Codex],
  ['opencode', Logo.OpenCode],
  ['opencode cli', Logo.OpenCode],
  ['claude', Logo.Claude],
  ['claude desktop', Logo.Claude],
  ['claude code', Logo.ClaudeCode],
  ['cursor', Logo.Cursor],
  ['cursor ide', Logo.Cursor],
  ['gemini', Logo.Gemini],
  ['gemini cli', Logo.GeminiCLI],
  ['github copilot', Logo.GitHubCopilot],
  ['github copilot cli', Logo.GitHubCopilot],
  ['chatgpt', Logo.OpenAI],
  ['cline', Logo.Cline],
  ['windsurf', Logo.Windsurf],
  ['antigravity', Logo.Antigravity],
  ['google antigravity', Logo.Antigravity],
])
export default function AgentLogo({ name, type }: Pick<Credential, 'name' | 'type'>) {
  const s = useSalon()
  const oauth = type === 'OAUTH'
  const Brand = oauth && logos.get(name.trim().toLowerCase())
  const FallbackIcon = oauth ? Icon.Terminal : Icon.Lock
  return Brand ? (
    <span className={s.brand}>
      {createElement(Brand, { 'aria-hidden': true, className: s.brandIcon })}
    </span>
  ) : (
    <span className={s.client}>
      <FallbackIcon aria-hidden className={s.icon} />
    </span>
  )
}
