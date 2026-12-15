defmodule GroupherServer.Test.Query.CMS.DocCover do
  @moduledoc false

  use GroupherServer.TestMate

  @doc_cover """
  query DocCover($slug: String!, $view: DocCoverView = PUBLIC) {
    docCover(community: $slug, view: $view) {
      cards { id }
      pinnedDocs { nodeId }
    }
  }
  """

  setup do
    {:ok, community} = mock_community()
    %{community: community}
  end

  test "guests can read the public document cover", %{community: community} do
    response = doc_cover(%{"slug" => community.slug})

    refute Map.has_key?(response, "errors")
    assert %{"data" => %{"docCover" => %{"cards" => [], "pinnedDocs" => []}}} = response
  end

  test "guests still need to sign in to read the dashboard cover", %{community: community} do
    assert %{
             "data" => %{"docCover" => nil},
             "errors" => [
               %{"path" => ["docCover"], "extensions" => %{"code" => 4301}}
             ]
           } = doc_cover(%{"slug" => community.slug, "view" => "DASHBOARD"})
  end

  defp doc_cover(variables) do
    simu_conn(:guest)
    |> post("/graphiql", query: @doc_cover, variables: variables)
    |> json_response(200)
  end
end
