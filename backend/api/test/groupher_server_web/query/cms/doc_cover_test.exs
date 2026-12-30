defmodule GroupherServer.Test.Query.CMS.DocCover do
  @moduledoc false

  use GroupherServer.TestMate

  alias CMS.Docs.Collections

  @doc_cover """
  query DocCover($slug: String!, $collectionId: ID!, $view: DocCoverView = PUBLIC) {
    docCover(community: $slug, collectionId: $collectionId, view: $view) {
      cards { id }
      pinnedDocs { nodeId }
    }
  }
  """

  setup do
    {:ok, community} = mock_community()
    {:ok, target} = Collections.ensure_default(community)
    %{variables: %{"slug" => target.slug, "collectionId" => target.docs_collection_id}}
  end

  test "guests can read the public document cover", %{variables: variables} do
    response = doc_cover(variables)

    refute Map.has_key?(response, "errors")
    assert %{"data" => %{"docCover" => %{"cards" => [], "pinnedDocs" => []}}} = response
  end

  test "guests still need to sign in to read the dashboard cover", %{variables: variables} do
    assert %{
             "data" => %{"docCover" => nil},
             "errors" => [
               %{"path" => ["docCover"], "extensions" => %{"code" => 4301}}
             ]
           } = doc_cover(Map.put(variables, "view", "DASHBOARD"))
  end

  defp doc_cover(variables) do
    simu_conn(:guest)
    |> post("/graphql", query: @doc_cover, variables: variables)
    |> json_response(200)
  end
end
