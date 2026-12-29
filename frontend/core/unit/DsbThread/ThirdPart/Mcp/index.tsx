import Credentials from '~/unit/DsbThread/ThirdPart/Credentials'

export default function McpTokens({
  community,
  accountScope,
}: {
  community: string
  accountScope: string
}) {
  return (
    <Credentials
      accountScope={accountScope}
      allowEmptyPermissions
      community={community}
      tPrefix='dsb.mcp'
      mode='MCP'
    />
  )
}
