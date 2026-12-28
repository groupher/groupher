defmodule GroupherServerWeb.McpGraphql.Policy do
  @moduledoc """
  MCP 源站名单及共享额度准入。

  Verified MCP operation -> channel lists -> quota bucket -> GraphQL

  名单通过后，每次已验证的业务请求在 resolver 执行前计数一次。直接 API 走独立入口。
  """

  alias GroupherServerWeb.McpGraphql.Quota

  @doc "Applies credential and community policy, then charges the matching grant or credential."
  def admit(credential, community, kind \\ :business) do
    policy = Application.get_env(:groupher_server, :mcp_channel_policy, %{})
    grant = Enum.find(credential.grants, &(&1.community && &1.community.slug == community))
    community_id = grant && grant.community_id

    denied? =
      credential.id in Map.get(policy, :deny_credentials, []) or
        community_id in Map.get(policy, :deny_communities, [])

    allowed? =
      credential.id in Map.get(policy, :allow_credentials, [credential.id]) and
        community_id in Map.get(policy, :allow_communities, [community_id])

    if allowed? and not denied? do
      charge(kind, credential, grant, policy)
    else
      {:error, :denied}
    end
  end

  defp charge(:discovery, credential, _grant, policy) do
    Quota.charge({:discovery, credential.id}, Map.get(policy, :discovery_requests_per_minute, 30))
  end

  defp charge(:business, credential, grant, policy) do
    bucket = if grant, do: {:grant, grant.id}, else: {:credential, credential.id}
    Quota.charge(bucket, Map.get(policy, :requests_per_minute, 60))
  end
end
