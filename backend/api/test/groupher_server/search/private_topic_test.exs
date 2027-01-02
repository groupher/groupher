defmodule GroupherServer.Search.PrivateTopicTest do
  @moduledoc "私有选版只向原成员实例提供条件真值，公开索引始终清空内容。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Repo, Search}
  alias CMS.Model.{BindingInstance, PostPublication}

  test "同批按本人和原实例授权，退会及重新加入后原证据失效" do
    keys = [:event_hub_live_scopes, :event_hub_live_topics]
    previous = Enum.map(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:groupher_server, key, value)
        {key, :error} -> Application.delete_env(:groupher_server, key)
      end)

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions,
      :search
    ])

    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    EventHub.install_registry!()

    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    params = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)

    grant = %{params | action: :grant, user_id: reader.id, boundary: 1}

    assert {:ok, %{boundary: 2, receipt: %{"member_id" => member_id}}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    attrs =
      mock_attrs(:post, %{
        title: "private headline",
        community_id: site.id,
        author: %{user: owner}
      })

    attrs =
      attrs
      |> Map.delete(:body)
      |> Map.put(:body_bag, mock_body_bag(mock_rich_text("Docker private body")))

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    binding = Repo.get_by!(BindingInstance, article_id: post.id, community_id: site.id)

    assert {:ok, {_, [document]}} =
             Repo.transact_result(fn -> CMS.search_rebuild_batch({binding, :post}, nil, 10) end)

    assert %{state: :withdrawn} = document
    assert Enum.all?([:snapshot_id, :title, :plain_text], &is_nil(Map.get(document, &1)))
    assert {:ok, _} = Search.persist_documents([document])

    resource =
      Map.merge(document, %{
        community_id: site.id,
        private_boundary: fact.private_boundary,
        snapshot_id: fact.selection_ref
      })

    ctx = %Search.Ctx{
      registry: %{},
      entry: :match,
      purpose: :subscription_match,
      actor: reader.id,
      communities: [site.ref],
      anchor: fact.occurred_at
    }

    rule = %{
      "version" => 1,
      "communities" => [site.ref],
      "text" => "Docker",
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "thread", "op" => "eq", "value" => "post"}
        }
      ]
    }

    entry = %{key: "body", actor: reader.id, member_id: member_id, query: rule}

    title =
      Map.put(rule, "text", "")
      |> put_in(
        ["sources", Access.at(0), "filter"],
        %{"field" => "title", "op" => "contains", "value" => "headline"}
      )

    candidates = [
      entry,
      %{entry | key: "title", query: title},
      %{entry | key: "wrong-user", actor: other.id},
      %{entry | key: "missing", member_id: nil}
    ]

    assert {:ok, results} = Search.batch_match(resource, candidates, ctx)
    assert {:ok, {:matched, proof}} = results["body"]

    assert %{
             source: :private_snapshot,
             member_id: ^member_id,
             private_boundary: 2,
             matching_semantics_version: "post-fulltext:1"
           } = proof

    assert proof.snapshot_id == fact.selection_ref
    assert proof.index_watermark == resource.article_revision
    refute inspect(proof) =~ "private body"
    assert {:ok, {:matched, %{source: :private_snapshot}}} = results["title"]
    assert {:ok, :inaccessible} = results["wrong-user"]
    assert {:ok, :inaccessible} = results["missing"]

    assert {:ok, :inaccessible} =
             Search.match(Map.drop(resource, [:private_boundary, :community_id]), rule, ctx)

    assert {:ok, %{"body" => {:ok, :inaccessible}}} =
             Search.batch_match(%{resource | community_id: site.id + 1}, [entry], ctx)

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} = CMS.Communities.set_tag(post, tag.id, owner, Ecto.UUID.generate())

    assert {:ok, %{"body" => {:ok, {:matched, current}}}} =
             Search.batch_match(resource, [entry], ctx)

    expected =
      [[tag.id, tag.slug]]
      |> :erlang.term_to_binary([:deterministic])
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    assert current.tag_digest == expected
    assert current.tag_digest != proof.tag_digest
    assert current.body_hash == proof.body_hash
    assert current.snapshot_id == proof.snapshot_id
    assert current.index_watermark == proof.index_watermark

    assert {:ok, _} = CMS.Communities.unset_tag(post, tag.id, owner, Ecto.UUID.generate())

    assert {:ok, %{"body" => {:ok, {:matched, removed}}}} =
             Search.batch_match(resource, [entry], ctx)

    assert removed.tag_digest == proof.tag_digest

    revoked = %{grant | action: :revoke, member_id: member_id, boundary: 2}

    assert {:ok, %{boundary: 3}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), revoked)

    assert {:ok, %{"body" => {:ok, :inaccessible}}} = Search.batch_match(resource, [entry], ctx)

    assert {:ok, %{boundary: 4, receipt: %{"member_id" => renewed}}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    assert {:ok, %{"body" => {:ok, :inaccessible}}} = Search.batch_match(resource, [entry], ctx)

    assert {:ok, %{"body" => {:ok, :inaccessible}}} =
             Search.batch_match(resource, [%{entry | member_id: renewed}], ctx)

    assert {:ok, %{"body" => {:ok, :inaccessible}}} =
             Search.batch_match(
               %{resource | private_boundary: 4},
               [%{entry | member_id: renewed}],
               ctx
             )
  end
end
