defmodule GroupherServer.Test.CMS.MentionsGraphQueryPlanTest do
  @moduledoc "Checks the bounded current-edge lookup used by graph pagination."
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Repo
  alias CMS.Model.{Article, Mentions.Relation}

  test "source edge window uses its pagination index" do
    {_community, article, _attrs, _user} = mock_article(:post)

    query =
      from(relation in Relation,
        where: relation.source_article_id == ^article.id,
        order_by: [desc: relation.first_seen_at, desc: relation.id],
        limit: 20,
        select: relation.id
      )

    assert {:ok, plan} =
             Repo.transaction(fn ->
               "off" =
                 Repo.one!(
                   from(a in Article,
                     where: a.id == ^article.id,
                     select: fragment("set_config('enable_seqscan', 'off', true)")
                   )
                 )

               assert {:ok, plan} = Repo.explain(:all, query, wrap_in_transaction: false)
               plan
             end)

    assert String.contains?(plan, "mention_relations_source_article_id_page")
  end
end
