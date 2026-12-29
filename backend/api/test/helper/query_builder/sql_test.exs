defmodule GroupherServer.Test.Helper.QueryBuilder.SQLTest do
  @moduledoc """
  对照授权范围内的参考结果、实际 PostgreSQL 结果及 Pagi 两页。
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.Pagi
  alias CMS.Model.ArticleBindingTag
  alias Helper.ORM.Pagi.Order
  alias Helper.QueryBuilder.SQL

  @limits %{max_depth: 5, max_leaves: 8, max_in_values: 8, max_text_bytes: 64}
  @now ~U[2024-03-01 12:00:00Z]
  @fields %{
    id: %{
      type: :reference,
      value_type: :integer,
      nullable: false,
      ops: [:eq, :in],
      source: {:field, :user, :id}
    },
    name: %{
      type: :text,
      nullable: true,
      ops: [:prefix, :contains, :is_null],
      source: {:field, :user, :nickname}
    },
    city: %{
      type: :text,
      nullable: true,
      ops: [:contains, :is_null],
      source: {:field, :user, :location}
    },
    time: %{
      type: :utc_datetime,
      nullable: false,
      ops: [:within, :gte, :lt],
      source: {:field, :user, :inserted_at}
    }
  }

  test "OR 保留授权范围，LIKE 转义和 NULL 下的 NOT 与参考结果一致" do
    literal = "Ab%_\\中"
    users = Enum.map([literal, "前" <> literal, "abXY中", "ab%_中"], &user/1)
    outsider = user(literal)
    root = scope(users)
    tree = {:or, [{:prefix, :name, "ab%_\\中"}, {:in, :id, [hd(users).id, outsider.id]}]}
    assert {:ok, query} = SQL.filter(root, tree, @fields, @limits)
    {sql, params} = Ecto.Adapters.SQL.to_sql(:all, Repo, query)
    assert sql =~ "ILIKE"
    refute sql =~ "中"
    assert "ab\\%\\_\\\\中%" in params
    assert ids(query) == [hd(users).id]

    for op <- [:prefix, :contains] do
      tree = {:and, [{op, :name, literal}, {:not, {:contains, :city, "东京"}}, {:is_null, :city}]}
      assert {:ok, query} = SQL.filter(root, tree, @fields, @limits)

      expected =
        Enum.filter(users, fn u ->
          match =
            if op == :prefix,
              do: String.starts_with?(u.nickname, literal),
              else: String.contains?(u.nickname, literal)

          match and is_nil(u.location)
        end)

      assert ids(query) == Enum.sort(Enum.map(expected, & &1.id))
    end
  end

  test "固定 UTC 正午跨闰日，左闭右开，同秒由 Pagi 以 ID 决胜" do
    start = ~U[2024-02-29 12:00:00Z]
    times = [DateTime.add(start, -1), start, start, start, @now, DateTime.add(@now, 1)]

    users =
      Enum.map(times, fn time ->
        user("窗口") |> Ecto.Changeset.change(inserted_at: time) |> Repo.update!()
      end)

    root = scope(users)
    tree = {:within, :time, "1d"}
    assert {:error, :invalid_value} = SQL.filter(root, tree, @fields, @limits)
    assert {:ok, query} = SQL.filter(root, tree, @fields, @limits, now: @now)

    expected =
      users
      |> Enum.filter(fn u ->
        DateTime.compare(u.inserted_at, start) != :lt and
          DateTime.compare(u.inserted_at, @now) == :lt
      end)
      |> Enum.map(& &1.id)
      |> Enum.sort(:desc)

    assert length(expected) == 3

    assert {:ok, order} =
             Order.new(%{
               fields: [:inserted_at, :id],
               directions: [:desc, :desc],
               cursor_fields: [:inserted_at, :id]
             })

    actual =
      Enum.flat_map([1, 2], fn page ->
        assert {:ok, result} =
                 ORM.pagi(query, %Pagi.Params.Offset{page: page, size: 2},
                   for: User,
                   order: order
                 )

        assert result.total_count == 3
        Enum.map(result.entries, & &1.id)
      end)

    assert actual == expected

    assert {:ok, direct} =
             SQL.filter(
               root,
               {:and, [{:gte, :time, start}, {:lt, :time, @now}]},
               @fields,
               @limits
             )

    assert ids(direct) == Enum.sort(expected)
    fractional = DateTime.add(@now, 1, :microsecond)
    assert {:ok, query} = SQL.filter(root, {:lt, :time, fractional}, @fields, @limits)
    assert ids(query) == Enum.sort(Enum.map(Enum.take(users, 5), & &1.id))
  end

  test "分页拒绝预置排序与截断，普通列表保留调用方设置，映射错误整单失败" do
    root = scope([user("甲"), user("乙")])
    tree = {:eq, :id, 1}
    ordered = order_by(root, [user: u], desc: u.id)

    for query <- [ordered, limit(root, 1), offset(root, 1)] do
      assert {:error, :invalid_pagination_query} = SQL.filter(query, tree, @fields, @limits)
    end

    list = limit(ordered, 1)
    assert {:ok, query} = SQL.filter(list, tree, @fields, @limits, mode: :list)
    assert query.order_bys == list.order_bys
    assert query.limit == list.limit

    for source <- [
          {:field, :absent, :id},
          {:field, :user, :absent},
          {:field, :user, :viewer_has_followed},
          {:predicate, fn _, _ -> false end}
        ] do
      fields = put_in(@fields, [:id, :source], source)
      assert {:error, :invalid_mapping} = SQL.filter(root, tree, fields, @limits)
    end
  end

  test "整树预算和操作校验先于领域回调" do
    fields = put_in(@fields, [:id, :source], {:predicate, fn _, _ -> flunk("非法树不能编译") end})
    root = from(u in User, as: :user)
    leaf = {:eq, :id, 1}

    assert {:error, :unknown_field} =
             SQL.filter(root, {:or, [leaf, {:eq, :missing, 1}]}, fields, @limits)

    assert {:error, :budget_exceeded} =
             SQL.filter(root, {:and, [leaf, leaf]}, fields, %{@limits | max_leaves: 1})
  end

  test "不可绑定的第二个叶子使整树在 SQL 构造前失败" do
    fields = put_in(@fields, [:id, :source], {:predicate, fn _, _ -> flunk("非法树不能编译") end})
    root = from(u in User, as: :user)
    nul = "a" <> <<0>> <> "b"

    for invalid <- [
          {:contains, :name, nul},
          {:prefix, :name, nul},
          {:in, :id, [1, 9_223_372_036_854_775_808]}
        ] do
      tree = {:or, [{:eq, :id, 1}, invalid]}
      assert {:error, :invalid_value} = SQL.filter(root, tree, fields, @limits)
    end

    text_fields = put_in(fields, [:id, :value_type], :string)
    tree = {:and, [{:eq, :id, "ok"}, {:in, :id, ["ok", nul]}]}
    assert {:error, :invalid_value} = SQL.filter(root, tree, text_fields, @limits)
  end

  test "Gate 绑定内 EXISTS 区分无标签与另一社区标签，枚举和布尔使用 schema 类型" do
    {community, shared, _, owner} = mock_article(:post)
    {_, local, _, _} = mock_article(:post, community, owner)
    {:ok, other} = mock_community(owner)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn ->
               CMS.Articles.BindingPersist.mirror(shared, other, Ecto.UUID.generate())
             end)

    {:ok, tag} =
      CMS.Communities.create_tag(
        community,
        :post,
        mock_attrs(:community_tag),
        owner,
        Ecto.UUID.generate()
      )

    {:ok, _} = CMS.Communities.set_tag(local, tag.id, owner, Ecto.UUID.generate())
    visible = CMS.Articles.Pagination.public_binding_ids(:post)

    root =
      from(a in Article,
        as: :article,
        join: b in ArticleBinding,
        as: :binding,
        on: b.article_id == a.id,
        where: b.id in subquery(visible) and a.id in ^[local.id, shared.id],
        select: {a.id, b.community_id}
      )

    fields = %{
      thread: %{
        type: :enum,
        values: [:post],
        ops: [:in],
        nullable: false,
        source: {:field, :binding, :thread}
      },
      locked: %{
        type: :boolean,
        ops: [:eq],
        nullable: false,
        source: {:field, :article, :comments_locked}
      },
      tag: %{
        type: :reference,
        value_type: :integer,
        ops: [:eq],
        nullable: false,
        source: {:predicate, &has_tag/2}
      }
    }

    match = {:eq, :tag, tag.id}
    tree = {:and, [{:in, :thread, [:post]}, {:eq, :locked, false}, match]}
    assert {:ok, query} = SQL.filter(root, tree, fields, @limits)
    assert Repo.all(query) == [{local.id, community.id}]
    assert {:ok, query} = SQL.filter(root, {:not, match}, fields, @limits)

    assert Enum.sort(Repo.all(query)) ==
             Enum.sort([{shared.id, community.id}, {shared.id, other.id}])
  end

  defp has_tag(:eq, id) do
    tags =
      from(t in ArticleBindingTag,
        where: t.article_binding_id == parent_as(:binding).id and t.tag_id == ^id,
        select: 1
      )

    {:ok, dynamic(exists(tags))}
  end

  defp user(name) do
    {:ok, user} = db_insert(:user, %{nickname: name, location: nil})
    user
  end

  defp scope(users) do
    allowed = Enum.map(users, & &1.id)
    from(u in User, as: :user, where: u.id in ^allowed)
  end

  defp ids(query) do
    query |> select([user: u], u.id) |> Repo.all() |> Enum.sort()
  end
end
