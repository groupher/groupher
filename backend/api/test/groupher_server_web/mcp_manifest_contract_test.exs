defmodule GroupherServerWeb.McpManifestContractTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Accounts
  alias GroupherServerWeb.McpGraphql.Operation

  @mapping %{
    "current_user" => "CurrentUser",
    "community_analysis_overview" => "McpAnalysisTrendsOverview",
    "community_analysis_pages" => "McpAnalysisTrendPages",
    "community_analysis_sources" => "McpAnalysisTrendSources",
    "community_analysis_traffic" => "McpAnalysisTrendTraffic"
  }

  test "every manifest handler emits the matching registered Phoenix operation" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    {:ok, %{token: token}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "manifest contract",
        [%{community_id: community.id, permissions: %{"analysis.web.read" => true}}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    {:ok, credential} = Accounts.verify_mcp_credential(token)

    {json, 0} =
      System.cmd("pnpm", ["exec", "tsx", "test/manifest-requests.ts", community.slug],
        cd: Path.expand("../../../mcp", __DIR__)
      )

    requests = Jason.decode!(json)
    assert MapSet.new(requests, & &1["tool"]) == MapSet.new(Map.keys(@mapping))
    assert Enum.sort(Map.values(@mapping)) == Enum.sort(Operation.names())

    for %{"tool" => tool, "query" => document} = request <- requests do
      name = Map.fetch!(@mapping, tool)
      assert {:ok, ^name} = Operation.validate(request, credential)
      renamed = String.replace(document, name, "Unregistered", global: false)

      assert {:error, :operation_not_allowed} =
               Operation.validate(%{request | "query" => renamed}, credential)
    end

    identity = Enum.find(requests, &(&1["tool"] == "current_user"))
    document = identity["query"]

    for variant <- [
          String.replace(document, "sessionState", "identity: sessionState"),
          String.replace(document, "isValid", "isValid __typename"),
          String.replace(document, "isValid", "...Fields") <>
            " fragment Fields on SessionState { isValid }",
          document <> " query Second { __typename }"
        ] do
      assert {:error, :operation_not_allowed} =
               Operation.validate(
                 Map.merge(identity, %{"query" => variant, "operationName" => "CurrentUser"}),
                 credential
               )
    end
  end
end
