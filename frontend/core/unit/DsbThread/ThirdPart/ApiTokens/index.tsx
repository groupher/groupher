import Credentials from '~/unit/DsbThread/ThirdPart/Credentials'

export default function ApiTokens({
  community,
  accountScope,
}: {
  community: string
  accountScope: string
}) {
  return (
    <Credentials
      accountScope={accountScope}
      allowEmptyPermissions={false}
      community={community}
      tPrefix='dsb.api_tokens'
      mode='API'
    />
  )
}
