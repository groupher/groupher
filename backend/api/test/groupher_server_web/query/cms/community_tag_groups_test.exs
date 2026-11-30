defmodule GroupherServer.Test.Query.CMS.CommunityTagGroups do
  @moduledoc false

  use GroupherServer.TestMate

  defmodule BatchSchema do
    @moduledoc false
    use Absinthe.Schema

    query do
      field :tags, list_of(:tag) do
        resolve(fn _, _, %{context: %{tags: tags}} -> {:ok, tags} end)
      end
    end

    object :tag do
      field :group, :string do
        resolve(&GroupherServerWeb.Resolvers.CMS.Communities.community_tag_group_title/3)
      end
    end
  end

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)

    guest_conn = simu_conn(:guest)
    tag_attrs = mock_attrs(:community_tag)

    {:ok, ~m(guest_conn community tag_attrs user)a}
  end

  describe "[cms query community tag groups]" do
    @query S.Community.q(:community_tag_groups)

    test "group field fallback batches unloaded titles in one query", %{
      community: community,
      user: user
    } do
      [first, second] =
        for title <- ["First", "Second"] do
          assert {:ok, group} =
                   CMS.Communities.create_tag_group(
                     community,
                     :post,
                     %{title: title},
                     user,
                     Ecto.UUID.generate()
                   )

          group
        end

      owner = self()
      handler = {__MODULE__, make_ref()}
      event = Repo.config()[:telemetry_prefix] ++ [:query]

      :ok = :telemetry.attach(handler, event, &__MODULE__.count_title_read/4, owner)

      try do
        for {tags, expected, queries} <- [
              {[%{group_id: first.id}], ["First"], 1},
              {Enum.map([first.id, second.id, first.id, -1], &%{group_id: &1}),
               ["First", "Second", "First", nil], 1},
              {[%{tag_group: %{title: "Loaded"}}, %{group: "Cached"}, %{}],
               ["Loaded", "Cached", nil], 0}
            ] do
          assert {:ok, %{data: %{"tags" => rows}}} =
                   Absinthe.run("{ tags { group } }", BatchSchema, context: %{tags: tags})

          assert Enum.map(rows, & &1["group"]) == expected
          for _ <- List.duplicate(:query, queries), do: assert_received(:tag_title_read)
          refute_received :tag_title_read
        end
      after
        :telemetry.detach(handler)
      end
    end

    test "guest user can get tag groups ordered by group index",
         ~m(guest_conn community tag_attrs user)a do
      {:ok, resources} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "Resources"},
          user,
          Ecto.UUID.generate()
        )

      {:ok, general} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "General"},
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Communities.reindex_tag_groups(
          community,
          :post,
          [
            %{id: resources.id, index: 1},
            %{id: general.id, index: 0}
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, resource_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          Map.merge(tag_attrs, %{group_id: resources.id}),
          user,
          Ecto.UUID.generate()
        )

      {:ok, general_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          tag_attrs |> unique_community_tag_attrs("2") |> Map.merge(%{group_id: general.id}),
          user,
          Ecto.UUID.generate()
        )

      results =
        guest_conn
        |> gq_query(@query, %{community: community.slug, thread: "POST"})

      assert Enum.map(results, & &1["title"]) == ["General", "Resources"]

      [general_group, resources_group] = results

      assert get_in(general_group, ["tags", Access.at(0), "id"]) == to_string(general_tag.id)
      assert get_in(resources_group, ["tags", Access.at(0), "id"]) == to_string(resource_tag.id)
    end

    test "guest user can get post tag stats through tag groups",
         ~m(guest_conn community tag_attrs user)a do
      {:ok, article_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          Map.merge(tag_attrs, %{group: "General"}),
          user,
          Ecto.UUID.generate()
        )

      post_attrs = mock_attrs(:post) |> Map.merge(%{community_tags: [article_tag.id]})

      {:ok, _post} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :post,
          post_attrs,
          user
        )

      results =
        guest_conn
        |> gq_query(@query, %{community: community.slug, thread: "POST"})

      stats = results |> List.first() |> get_in(["tags", Access.at(0), "stats"])

      assert stats["contentsCount"] == 1
      assert stats["todayContentsCount"] == 1
    end
  end

  def count_title_read(_, _, metadata, owner) do
    if String.contains?(metadata.query, "community_tag_groups"), do: send(owner, :tag_title_read)
  end
end
