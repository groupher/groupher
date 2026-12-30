defmodule GroupherServerWeb.Middleware.DocsCollection do
  @moduledoc """
  在 FrontDesk 解析社区后选定文档集合。后续只传递已核对归属的社区。

      FrontDesk -> DocsCollection -> Docs resolver
  """
  @behaviour Absinthe.Middleware

  alias GroupherServer.CMS
  alias GroupherServerWeb.ErrorResponse

  @doc "拒绝无效、已归档或属于其他社区的集合，保留上游错误。"
  def call(
        %{state: :unresolved, errors: [], arguments: %{community: community, collection_id: id}} =
          resolution,
        _
      ) do
    case CMS.docs_collection_target(community, id) do
      {:ok, target} ->
        arguments =
          resolution.arguments |> Map.delete(:collection_id) |> Map.put(:community, target)

        %{resolution | arguments: arguments}

      {:error, :invalid_docs_collection} ->
        unavailable(resolution)
    end
  end

  def call(%{state: :unresolved, errors: []} = resolution, _), do: unavailable(resolution)
  def call(resolution, _), do: resolution

  defp unavailable(resolution) do
    ErrorResponse.put_error(resolution, CMS.docs_publication_read_unavailable())
  end
end
