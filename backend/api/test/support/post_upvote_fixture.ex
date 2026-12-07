defmodule GroupherServer.Test.PostUpvoteFixture do
  @moduledoc "Runs the projection stage of this fixture's committed Post vote events."
  import Ecto.Query
  import ExUnit.Assertions
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.{Effects, PostUpvoteDelivery}
  alias CMS.Model.{Article, ArticleBinding, Community}

  def project!(%Article{id: id}) do
    Effects.pending_post_upvotes()
    |> where([e], e.resource_id == ^id)
    |> project_events!()
  end

  def project!(%Community{id: id}) do
    posts =
      from(b in ArticleBinding, where: b.community_id == ^id, select: type(b.article_id, :string))

    Effects.pending_post_upvotes()
    |> where([e], e.resource_id in subquery(posts))
    |> project_events!()
  end

  defp project_events!(query) do
    for event <- Repo.all(query) do
      assert {:ok, _} = PostUpvoteDelivery.project(event)
    end
  end
end
