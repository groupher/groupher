defmodule GroupherServer.Search.DirectoryTest do
  @moduledoc "真实 Accounts 与 CMS 目录通过 Search 授权、过滤、建议和分页。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Performance, Repo, Search}
  alias CMS.Model.{Community, CommunityLifecycle}
  alias Performance.SqlCapture

  setup do
    {:ok, actor} = db_insert(:user)
    {:ok, registry} = Search.registry([Accounts, CMS])

    ctx = %Search.Ctx{
      registry: registry,
      entry: :global,
      purpose: :global_search,
      actor: actor.id,
      communities: []
    }

    %{ctx: ctx, actor: actor}
  end

  test "相同关键词按可信用途先过滤再限量", %{ctx: ctx} do
    token = Ecto.UUID.generate()
    {:ok, allowed} = db_insert(:user, %{nickname: "允许#{token}中段"})

    hidden =
      for i <- 1..15 do
        {:ok, user} = db_insert(:user, %{nickname: "隐藏#{token}#{i}"})
        user.id
      end

    input = query("user", token)
    assert {:ok, [%{hits: hits}]} = Search.suggest(input, ctx)
    assert Enum.map(hits, & &1.id) == Enum.reverse(hidden)
    editor = %{ctx | purpose: :editor_reference, entry: :suggest}
    assert {:ok, [%{hits: ^hits}]} = Search.suggest(input, editor)
    mention = %{editor | purpose: :mention, mention_user_ids: [allowed.id]}
    assert {:ok, [%{hits: [visible]}]} = Search.suggest(input, mention)
    assert visible.id == allowed.id
    assert Map.keys(visible) |> Enum.sort() == [:avatar, :id, :login, :nickname]
    assert {:ok, [%{hits: []}]} = Search.suggest(input, %{mention | mention_user_ids: []})

    assert {:error, :capability_unavailable} =
             Search.suggest(input, %{mention | mention_user_ids: nil})

    assert {:error, :capability_unavailable} = Search.suggest(input, %{mention | actor: nil})

    assert {:error, :capability_unavailable} =
             Search.suggest(input, %{mention | actor: 9_223_372_036_854_775_807})

    assert {:error, :invalid_query} =
             Search.suggest(Map.put(input, "purpose", "global_search"), mention)
  end

  test "用户分页、字面量匹配和结构条件独立生效", %{ctx: ctx} do
    key = String.slice(Ecto.UUID.generate(), 0, 8)
    {:ok, target} = db_insert(:user, %{login: "user#{key}name", nickname: "含%_\\标记"})
    {:ok, other} = db_insert(:user, %{nickname: "用户#{key}其他"})
    input = query("user", key)

    assert {:ok, %{total_count: 2, entries: [first], has_next_page: true}} =
             Search.run(input, ctx, %{offset: %{page: 1, size: 1}})

    assert first.id == other.id

    assert {:ok, %{total_count: 2, entries: [second], has_next_page: false}} =
             Search.run(input, ctx, %{offset: %{page: 2, size: 1}})

    assert second.id == target.id
    assert {:ok, [%{hits: [^second]}]} = Search.suggest(filter(input, "nickname", "%_\\"), ctx)

    assert {:ok, [%{hits: [^second]}]} =
             Search.suggest(filter(query("user", "%_\\"), "login", key), ctx)

    assert {:error, :invalid_filter} = Search.run(filter(input, "email", key), ctx, nil)

    assert {:error, :capability_unavailable} =
             Search.run(Map.put(input, "communities", ["x"]), ctx, nil)

    assert {:error, :unsupported_pagination} = Search.run(input, ctx, %{cursor: %{first: 1}})
    assert {:ok, %{page: 1, size: 20, total_count: 2}} = Search.run(input, ctx, nil)
  end

  test "社区目录按稳定引用选择，改名和撤权后重新发现", %{actor: actor, ctx: ctx} do
    {:ok, a} = mock_community(actor)
    {:ok, b} = mock_community(actor)
    ctx = %{ctx | communities: [a.ref, b.ref]}
    input = query("community", "community")
    assert {:ok, %{total_count: 2, entries: entries}} = Search.run(input, ctx, nil)
    assert MapSet.new(entries, & &1.ref) == MapSet.new(ctx.communities)
    selected = Map.put(input, "communities", [a.ref])
    assert {:ok, %{total_count: 1, entries: [found]}} = Search.run(selected, ctx, nil)
    assert found.ref == a.ref

    assert {:ok, %{total_count: 0, entries: []}} =
             Search.run(Map.put(input, "communities", []), ctx, nil)

    assert {:ok, [%{hits: []}]} = Search.suggest(Map.put(input, "communities", []), ctx)

    assert {:error, :capability_unavailable} =
             Search.run(selected, %{ctx | communities: [b.ref]}, nil)

    slug = "renamed-" <> String.slice(Ecto.UUID.generate(), 0, 8)
    assert {1, _} = Repo.update_all(from(c in Community, where: c.id == ^a.id), set: [slug: slug])

    assert {:ok, [%{hits: [%{slug: ^slug}]}]} =
             Search.suggest(Map.put(selected, "text", slug), ctx)

    assert {1, _} =
             Repo.update_all(from(c in CommunityLifecycle, where: c.community_id == ^a.id),
               set: [state: :suspended]
             )

    assert {:error, :capability_unavailable} = Search.run(selected, ctx, nil)
    assert {:ok, %{total_count: 1, entries: [remaining]}} = Search.run(input, ctx, nil)
    assert remaining.ref == b.ref
  end

  test "混合建议按来源顺序返回，整单校验先于任何检索", %{ctx: ctx, actor: actor} do
    {:ok, community} = mock_community(actor)
    ctx = %{ctx | communities: [community.ref], entry: :suggest}
    token = String.slice(Ecto.UUID.generate(), 0, 8)
    {:ok, user} = db_insert(:user, %{nickname: "社区#{token}"})

    assert {1, _} =
             Repo.update_all(from(c in Community, where: c.id == ^community.id),
               set: [title: "用户#{token}"]
             )

    input = %{
      query("community", token)
      | "sources" => [%{"resource" => "community"}, %{"resource" => "user"}]
    }

    assert {:ok, [%{resource: :community, hits: [site]}, %{resource: :user, hits: [person]}]} =
             Search.suggest(input, ctx)

    assert site.ref == community.ref and person.id == user.id

    invalid =
      put_in(input, ["sources", Access.at(1), "filter"], %{
        "field" => "email",
        "op" => "contains",
        "value" => token
      })

    {{:error, :invalid_filter}, evidence} =
      SqlCapture.capture(token, "invalid", fn -> Search.suggest(invalid, ctx) end)

    assert SqlCapture.counts(evidence.queries)["sql-count"] == 1
    refute Enum.any?(evidence.queries, &(&1.source == "users"))
  end

  test "建议不计数，直接分页保留精确总数", %{ctx: ctx, actor: actor} do
    input = query("user", actor.login)

    for {mode, expected} <- [suggest: 1, run: 2] do
      {{:ok, _}, evidence} =
        SqlCapture.capture(to_string(actor.id), "directory", fn ->
          case mode do
            :run -> Search.run(input, ctx, nil)
            :suggest -> Search.suggest(input, ctx)
          end
        end)

      counts = SqlCapture.counts(evidence.queries)
      assert counts["sql-count"] == expected
      IO.inspect({mode, expected, counts["query-us"]}, label: "S3.1")
    end
  end

  defp query(resource, text) do
    %{"version" => 1, "text" => text, "sources" => [%{"resource" => resource}]}
  end

  defp filter(input, name, value) do
    put_in(input, ["sources", Access.at(0), "filter"], %{
      "field" => name,
      "op" => "contains",
      "value" => value
    })
  end
end
