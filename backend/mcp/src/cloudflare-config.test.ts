import { afterEach, expect, it, vi } from 'vitest'

vi.mock('cf/config', () => ({
  defineConfig: (config: unknown) => config,
  bindings: {
    text: (value: string) => ({ value }),
    secret: () => ({ secret: true }),
    kv: (value: unknown) => value,
    durableObject: (value: unknown) => value,
  },
  exports: { durableObject: (value: unknown) => value },
}))

import configuration from '../cloudflare.config.ts'

afterEach(() => vi.unstubAllEnvs())

it('传递Dev Hub提供的Monitor端点、健康验证配置与关闭开关', () => {
  const values = {
    MCP_INSIGHTS_ENDPOINT: 'https://monitor.example/internal/monitor/mcp-calls',
    SERVICE_AUTH_ISSUER: 'https://auth.example',
    SERVICE_AUTH_JWKS_URL: 'https://auth.example/.well-known/jwks.json',
    MCP_INSIGHTS_ENABLED: 'false',
    MCP_INSIGHTS_FEEDBACK_ENABLED: 'false',
  }
  for (const [key, value] of Object.entries(values)) vi.stubEnv(key, value)
  const config = (
    configuration as unknown as (options: { mode: string }) => {
      worker: { env: Record<string, { value: string }> }
    }
  )({ mode: 'development' })
  for (const [key, value] of Object.entries(values)) {
    expect(config.worker.env[key]).toEqual({ value })
  }
})
