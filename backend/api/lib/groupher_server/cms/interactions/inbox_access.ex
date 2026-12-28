defmodule GroupherServer.CMS.Interactions.InboxAccess do
  @moduledoc """
  处理统一互动通知，核验原发生、当前原 Fact、原范围和作者。
  不通过当前关注、物理绑定或同一演员的新互动重建旧事实。

      原事件或通知候选 -> 原发生 -> 当前 Gate -> 有效成员集合
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Interactions.{InboxOrigin, Model.NoticeOrigin}

  alias CMS.Model.{
    Article,
    ArticleUpvote,
    ArticleCollect,
    BindingInstance,
    Comment,
    CommentUpvote,
    CommunityDashboard
  }

  alias CMS.Gate.Context.Scope

  @doc "在专用领取事务内核验当前成员及原终局。"
  def deliver(events) when is_list(events) and length(events) <= 200 do
    with true <- Repo.in_transaction?(),
         {:ok, rows} <- origins(events),
         {:ok, visible, _versions} <- authorized(rows),
         {:ok, facts} <- notification_facts(rows, visible) do
      case facts do
        [] -> {:ok, :terminated}
        _ -> Messaging.deliver_isolated_interactions_in_transaction(facts)
      end
    else
      _ -> {:error, :interaction_inbox_unavailable}
    end
  end

  defp origins(events) do
    refs = Enum.map(events, & &1.fact_ref)

    originals =
      Repo.all(from(o in NoticeOrigin, where: o.fact_ref in ^refs))
      |> Map.new(&{&1.fact_ref, &1})

    Enum.reduce_while(events, {:ok, []}, fn event, {:ok, rows} ->
      origin = originals[event.fact_ref]

      cond do
        event.identity_erased_at || is_nil(event.identity_ref) ||
          is_nil(event.author_user_ref) || event.identity_ref == event.author_user_ref ->
          {:cont, {:ok, rows}}

        is_nil(origin) ->
          {:halt, {:error, :interaction_origin_unverified}}

        not is_nil(origin.erased_at) ->
          {:cont, {:ok, rows}}

        valid?(origin, event) ->
          {:cont, {:ok, [origin | rows]}}

        true ->
          {:halt, {:error, :interaction_origin_conflict}}
      end
    end)
  end

  defp valid?(origin, event) do
    source =
      case event.action do
        :add ->
          origin.event_id == event.id and origin.operation_ref == event.operation_ref and
            origin.occurred_at == event.occurred_at and origin.community_id == event.community_ref and
            origin.binding_ref == event.binding_ref

        :remove ->
          origin.remove_event_id == event.id and origin.removed_at == event.occurred_at
      end

    source and InboxOrigin.same_target?(origin, event)
  end

  @doc "读侧只复核本人同一原事实，授权不完整时拒绝整批。"
  def visible(recipient, rows) when is_integer(recipient) and length(rows) <= 500 do
    refs = Enum.map(rows, &elem(&1.occurrence, 1))

    with true <- Repo.in_transaction?(),
         origins <- Repo.all(from(o in NoticeOrigin, where: o.fact_ref in ^refs)),
         by_ref = Map.new(origins, &{&1.fact_ref, &1}),
         true <- Enum.all?(rows, &matches?(&1, recipient, by_ref[elem(&1.occurrence, 1)])),
         {:ok, visible, versions} <- authorized(origins) do
      ids =
        for row <- rows, MapSet.member?(visible, elem(row.occurrence, 1)), into: MapSet.new() do
          row.notice_id
        end

      proofs = Map.new(rows, &{&1.notice_id, Map.fetch!(versions, elem(&1.occurrence, 1))})
      {:ok, ids, proofs}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp matches?(row, recipient, %NoticeOrigin{} = origin) do
    row.actor_id == origin.actor_id and recipient == origin.recipient_id and
      DateTime.compare(row.occurred_at, origin.occurred_at) == :eq and
      row.scope == {to_string(origin.scope_type), origin.scope_ref} and
      row.group ==
        {to_string(origin.type), to_string(origin.target_type), origin.stable_target_ref}
  end

  defp matches?(_, _, _), do: false

  defp notification_facts(rows, visible) do
    facts =
      for row <- Enum.uniq_by(rows, & &1.fact_ref),
          row.removed_at || MapSet.member?(visible, row.fact_ref) do
        %{
          role: row.type,
          target_type: row.target_type,
          target_ref: target(row),
          fact_ref: row.fact_ref,
          actor_id: row.actor_id,
          recipient_id: row.recipient_id,
          occurred_at: row.occurred_at,
          scope: {row.scope_type, row.scope_ref},
          proof: if(row.removed_at, do: :withdrawn, else: :confirmed)
        }
      end

    {:ok, facts}
  end

  defp target(%{target_type: :comment, stable_target_ref: ref}), do: String.to_integer(ref)
  defp target(%{target_type: :article, article_ref: ref}), do: ref

  defp authorized(rows) do
    active =
      Enum.filter(rows, &(is_nil(&1.removed_at) and &1.thread in ~w(post blog changelog doc)))

    ids = Enum.flat_map(active, &[&1.actor_id, &1.recipient_id])
    users = Repo.all(from(u in User, where: u.id in ^ids and is_nil(u.interaction_detached_at)))
    actors = Map.new(users, &{&1.id, &1})
    articles = Enum.map(active, & &1.article_ref)
    scopes = Enum.map(active, & &1.scope_ref)

    with {:ok, dependencies} <- CMS.Articles.CoAuthors.Query.request_community_versions(articles),
         versions = Map.new(dependencies, fn {_, id, version} -> {id, version} end),
         {:ok, :current} <- CMS.Articles.CoAuthors.Query.verify_community_versions(versions),
         {:ok, targets} <- targets(active, actors),
         {:ok, facts} <- current_facts(active) do
      instances =
        Repo.all(
          from(i in BindingInstance,
            left_join: d in CommunityDashboard,
            on: d.community_id == i.community_id,
            where: i.id in ^scopes and is_nil(i.closed_at),
            select: {i.id, {i, d}}
          )
        )
        |> Map.new()

      visible =
        for row <- active,
            Map.has_key?(actors, row.actor_id),
            valid_scope?(row, instances),
            MapSet.member?(facts, {row.fact_ref, row.actor_id, target(row)}),
            visible_target?(row, targets),
            into: MapSet.new() do
          row.fact_ref
        end

      by_article = Enum.group_by(dependencies, &elem(&1, 0))

      proofs =
        Map.new(rows, fn row ->
          proof =
            Map.new(Map.get(by_article, row.article_ref, []), fn {_, id, version} ->
              {to_string(id), version}
            end)

          {row.fact_ref, proof}
        end)

      {:ok, visible, proofs}
    end
  end

  defp valid_scope?(%{scope_type: :shared}, _), do: true

  defp valid_scope?(row, instances) do
    case instances[row.scope_ref] do
      {%BindingInstance{} = instance, dashboard} ->
        instance.article_id == row.article_ref and instance.physical_binding_id == row.binding_ref and
          instance.community_id == row.community_id and thread_enabled?(row, dashboard)

      nil ->
        false
    end
  end

  defp thread_enabled?(
         %{target_type: :article, type: :upvote, thread: thread},
         %CommunityDashboard{enable: %{} = enable} = dashboard
       )
       when thread in ~w(post blog changelog doc) and map_size(enable) > 0 do
    match?(
      {:ok, _},
      CMS.Communities.Enable.thread?(%{dashboard: dashboard}, String.to_existing_atom(thread))
    )
  end

  defp thread_enabled?(%{target_type: :article, type: :upvote}, _dashboard), do: false
  defp thread_enabled?(_row, _dashboard), do: true

  defp visible_target?(row, targets) do
    key = {row.recipient_id, row.target_type, target(row), row.article_ref}

    MapSet.member?(targets, {key, row.binding_ref}) or
      (row.scope_type == :shared and MapSet.member?(targets, {key, :any}))
  end

  defp targets(rows, actors) do
    rows
    |> Enum.group_by(&{&1.recipient_id, &1.target_type, &1.thread, &1.community_id})
    |> Enum.reduce_while({:ok, MapSet.new()}, fn {{recipient, type, thread, community}, group},
                                                 {:ok, acc} ->
      case actors[recipient] do
        nil ->
          {:cont, {:ok, acc}}

        actor ->
          ids = Enum.map(group, &target/1)

          case target_query(type, thread, community, actor, ids) do
            %Ecto.Query{} = query ->
              found =
                Enum.reduce(Repo.all(query), acc, fn {id, article, binding}, set ->
                  key = {recipient, type, id, article}
                  set |> MapSet.put({key, binding}) |> MapSet.put({key, :any})
                end)

              {:cont, {:ok, found}}

            _ ->
              {:halt, {:error, :unavailable}}
          end
      end
    end)
  end

  defp target_query(:article, thread, _, actor, ids) when thread in ~w(post blog changelog doc) do
    context =
      if thread == "doc" do
        Scope.Doc.public()
      else
        Scope.Article.public(String.to_existing_atom(thread))
      end

    case CMS.Gate.scope(Article, actor, :read, context) do
      %Ecto.Query{} = scope ->
        from([a, gate_article_binding: binding] in scope,
          join: author in assoc(a, :author),
          where: a.id in ^ids and author.user_id == ^actor.id,
          select: {a.id, a.id, binding.id}
        )

      error ->
        error
    end
  end

  defp target_query(:comment, thread, community, actor, ids)
       when thread in ~w(post blog changelog doc) do
    context = Scope.Comment.for_thread(String.to_existing_atom(thread), community_id: community)

    case CMS.Gate.scope(Comment, actor, :read, context) do
      %Ecto.Query{} = scope ->
        from([c, gate_comment_binding: binding] in scope,
          where: c.id in ^ids and c.author_id == ^actor.id,
          select: {c.id, c.article_id, binding.id}
        )

      error ->
        error
    end
  end

  defp target_query(_, _, _, _, _), do: {:error, :unavailable}

  defp current_facts(rows) do
    rows
    |> Enum.group_by(&{&1.target_type, &1.type})
    |> Enum.reduce_while({:ok, MapSet.new()}, fn {type, group}, {:ok, acc} ->
      ids =
        Enum.map(group, fn row ->
          String.split(row.fact_ref, "/") |> List.last() |> String.to_integer()
        end)

      {model, field} = fact_model(type)
      query = from(f in model, where: f.id in ^ids, select: {f.id, f.user_id, field(f, ^field)})
      prefix = Enum.join(Tuple.to_list(type), "_")

      current =
        Enum.reduce(Repo.all(query), acc, fn {id, actor, target}, set ->
          MapSet.put(set, {"#{prefix}/#{id}", actor, target})
        end)

      {:cont, {:ok, current}}
    end)
  end

  defp fact_model({:article, :collect}), do: {ArticleCollect, :article_id}
  defp fact_model({:article, :upvote}), do: {ArticleUpvote, :article_id}
  defp fact_model({:comment, :upvote}), do: {CommentUpvote, :comment_id}
end
