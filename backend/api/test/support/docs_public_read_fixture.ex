defmodule GroupherServer.Test.DocsPublicReadFixture do
  @moduledoc """
  Prepares two public Docs with peer bindings in two Communities for read-scope tests.

      real seed publications in X -> same Article bindings in Y -> no public Y pages

  The extra bindings are test data, not evidence that Doc mirror commands have
  completed their migration. The caller owns the SQL Sandbox transaction.
  """

  alias GroupherServer.{CMS, Repo, Support}
  alias CMS.Articles.{BindingInstances, Numbering}
  alias CMS.Model.{ArticleBinding, DocsTreeNode}

  @doc "Builds two published Docs in X and numbered peer bindings without public pages in Y."
  def two_sites(opts \\ []) do
    {x, first, _, actor} = Support.Factory.mock_article(:doc)
    {_, second, _, _} = Support.Factory.mock_article(:doc, x, actor)
    {:ok, y} = Support.Factory.mock_community(actor)
    {:ok, y} = CMS.Docs.Collections.ensure_default(y)
    docs = [first, second]
    base = %{x: x, y: y, actor: actor, docs: docs}
    before_bind = Keyword.get(opts, :before_bind, fn _fixture -> {:ok, %{}} end)

    with {:ok, extra} <- before_bind.(base),
         {:ok, y_bindings} <- bind_all(docs, y) do
      x_bindings =
        Enum.map(docs, fn doc ->
          Repo.get_by!(ArticleBinding, article_id: doc.id, community_id: x.id)
        end)

      {:ok,
       base |> Map.merge(extra) |> Map.merge(%{x_bindings: x_bindings, y_bindings: y_bindings})}
    end
  end

  @doc "Adds a numbered binding and reachable public page in a new peer fixture Community."
  def publish_peer(doc, %{docs_collection_id: nil} = community) do
    {:ok, target} = CMS.Docs.Collections.ensure_default(community)
    publish_peer(doc, target)
  end

  def publish_peer(doc, community) do
    {:ok, community} = CMS.Docs.Collections.target(community, community.docs_collection_id)

    {:ok, binding} =
      Repo.transact(fn ->
        with {:ok, binding} <-
               Repo.insert(
                 ArticleBinding.changeset(%ArticleBinding{}, %{
                   article_id: doc.id,
                   community_id: community.id,
                   inner_id: doc.inner_id + 9
                 })
               ),
             {:ok, _} <- BindingInstances.open_in_transaction(binding, Ecto.UUID.generate()) do
          {:ok, binding}
        end
      end)

    Enum.reduce([:tab, :group, :page], nil, fn type, parent ->
      node =
        Repo.insert!(
          DocsTreeNode.changeset(%DocsTreeNode{}, %{
            community_id: community.id,
            collection_id: community.docs_collection_id,
            node_id: Ecto.UUID.generate(),
            parent_node_id: parent,
            stage: :public,
            type: type,
            title: doc.title,
            index: 0,
            doc_id: if(type == :page, do: doc.id)
          })
        )

      node.node_id
    end)

    binding
  end

  defp bind_all(docs, community) do
    Repo.transact(fn ->
      Enum.reduce_while(docs, {:ok, []}, fn doc, {:ok, bindings} ->
        with {:ok, binding} <-
               %ArticleBinding{}
               |> ArticleBinding.changeset(%{
                 article_id: doc.id,
                 community_id: community.id,
                 thread: :doc
               })
               |> Repo.insert(),
             {:ok, _} <- BindingInstances.open_in_transaction(binding, Ecto.UUID.generate()),
             {:ok, binding} <- Numbering.assign_binding_inner_id(binding) do
          {:cont, {:ok, bindings ++ [binding]}}
        else
          {:error, _} = error -> {:halt, error}
        end
      end)
    end)
  end
end
