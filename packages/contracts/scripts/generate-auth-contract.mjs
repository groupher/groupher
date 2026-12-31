import { readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

import { contractPaths } from './registry.mjs'

const paths = contractPaths('auth')
const source = JSON.parse(await readFile(paths.inputs[0], 'utf8'))
const tsTarget = paths.outputs[0]
const exTarget = paths.outputs[1]

const tsCodes = source.errorCodes.map((code) => `  ${code}: '${code}',`).join('\n')
const ts = `// Generated from auth.json by scripts/generate-auth-contract.mjs. Do not edit directly.\nexport const AUTH_ERROR = {\n${tsCodes}\n} as const\n\nexport type TAuthErrorCode = (typeof AUTH_ERROR)[keyof typeof AUTH_ERROR]\n\nexport const PHOENIX_BROWSER_TOKEN_CLAIMS = {\n  issuer: '${source.phoenixBrowserTokenClaims.issuer}',\n  audience: '${source.phoenixBrowserTokenClaims.audience}',\n  type: '${source.phoenixBrowserTokenClaims.type}',\n} as const\n`

const exCodes = source.errorCodes.map((code) => `    ${code.toLowerCase()}: "${code}"`).join(',\n')
const claims = source.phoenixBrowserTokenClaims
const ex = `# Generated from auth.json by packages/contracts/scripts/generate-auth-contract.mjs. Do not edit directly.
defmodule GroupherServer.Auth.Contract do
  @moduledoc """
  Phoenix mirror of the generated public auth protocol contract.

  Auth / Assets Hub response mapping
    -> Contract error-code vocabulary
    -> callers translate stable protocol codes for API responses

  Browser service-token claims follow the same contract and are consumed by
  Phoenix service-token verification. The shared auth.json defines
  the protocol values. The generator supplies their Elixir documentation.
  """

  @codes %{
${exCodes}
  }

  @phoenix_browser_token_claims %{
    issuer: "${claims.issuer}",
    audience: "${claims.audience}",
    type: "${claims.type}"
  }

  @doc "Returns the complete mapping from internal auth error keys to stable public protocol codes."
  @spec all() :: %{atom() => String.t()}
  def all, do: @codes

  for {name, _value} <- @codes do
    @doc "Returns the stable public protocol code for the corresponding auth error."
    @spec unquote(name)() :: String.t()
    def unquote(name)(), do: @codes[unquote(name)]
  end

  @doc "Returns the issuer, audience, and token type required for Phoenix browser access tokens."
  @spec phoenix_browser_token_claims() :: %{atom() => String.t()}
  def phoenix_browser_token_claims, do: @phoenix_browser_token_claims

  @doc "Returns the issuer claim required for Phoenix browser access tokens."
  @spec phoenix_token_issuer() :: String.t()
  def phoenix_token_issuer, do: @phoenix_browser_token_claims.issuer

  @doc "Returns the audience claim required for Phoenix browser access tokens."
  @spec phoenix_token_audience() :: String.t()
  def phoenix_token_audience, do: @phoenix_browser_token_claims.audience

  @doc "Returns the token type required for Phoenix browser access tokens."
  @spec phoenix_token_type() :: String.t()
  def phoenix_token_type, do: @phoenix_browser_token_claims.type
end
`

const outputs = [
  [tsTarget, ts],
  [exTarget, ex],
]
if (process.argv.includes('--check')) {
  const mismatches = []
  for (const [target, expected] of outputs) {
    const actual = await readFile(target, 'utf8')
    if (actual !== expected) mismatches.push(fileURLToPath(target))
  }
  if (mismatches.length) {
    console.error(`Generated auth contract is stale:\n${mismatches.join('\n')}`)
    process.exitCode = 10
  }
} else {
  await Promise.all(outputs.map(([target, content]) => writeFile(target, content)))
}
