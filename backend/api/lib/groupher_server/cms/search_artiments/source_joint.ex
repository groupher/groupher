defmodule GroupherServer.CMS.SearchArtiments.SourceJoint do
  @moduledoc """
  显式装配的文章来源事务。只记录权威变化和影响范围，正文留给领取端。

      命令最终状态 -> 修订 -> 原实例范围 -> EventHub 待派发事实
  """

  @threads [:post, :blog, :changelog, :doc]

  @doc "记录本次实例变化。"
  def binding(article, operation), do: binding(article, operation, :binding)

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Model.{Article, ArticleBinding, ArticlePublic, BindingInstance, Comment}
  alias CMS.Model.DocsReleaseArticle
  alias CMS.SearchArtiments.{Revisions, RevisionHistory, SourceEvents}

  defp on_source(fun) do
    case EventHub.live_registry(:search) do
      {:ok, _} -> fun.()
      {:error, :event_hub_disabled} -> {:ok, :disabled}
      error -> error
    end
  end

  @doc "在原命令完成阶段登记一次目标修订。"
  def article(%{thread: thread} = article, operation, action) when thread in @threads do
    on_source(fn ->
      record(article, operation, action, nil)
    end)
  end

  def article(_, _, _), do: {:ok, :disabled}

  @doc "在发布完成后核对已封存清单，按本次发布与移除登记来源。"
  def doc_release(release, published, deleted, operation) do
    on_source(fn ->
      changes =
        Enum.map(published, &{&1.article_id, :publish, &1.snapshot_id}) ++
          Enum.map(deleted, &{&1, :delete, nil})

      facts =
        Repo.all(
          from(m in DocsReleaseArticle,
            where: m.release_id == ^release.id,
            select: {m.article_id, m.action, m.snapshot_id}
          )
        )

      if release.sealed and Enum.sort(facts) == Enum.sort(changes) do
        with {:ok, local} <- local_removals(release.community_id, deleted) do
          Enum.reduce_while(changes, {:ok, []}, fn {id, action, _}, {:ok, ids} ->
            case release_change(id, action, local, operation) do
              {:ok, events} -> {:cont, {:ok, events ++ ids}}
              error -> {:halt, error}
            end
          end)
        end
      else
        {:error, :invalid_search_release}
      end
    end)
  end

  defp local_removals(_, []), do: {:ok, %{}}

  defp local_removals(community_id, deleted) do
    # 公开树已落库。只在其他社区仍有真实公开位置时保留文章修订。
    # Release 已核对目录差异与全局公开头。保留公开头时只刷新本次撤下的绑定。
    remaining =
      Repo.all(from(p in ArticlePublic, where: p.article_id in ^deleted, select: p.article_id))

    if remaining == [] do
      {:ok, %{}}
    else
      instances =
        Repo.all(
          from(i in BindingInstance,
            join: b in ArticleBinding,
            on:
              b.id == i.physical_binding_id and b.community_id == i.community_id and
                b.article_id == i.article_id,
            where:
              i.article_id in ^remaining and i.community_id == ^community_id and
                is_nil(i.closed_at) and b.thread == :doc
          )
        )

      local = Map.new(instances, &{&1.article_id, &1})

      if length(instances) == length(remaining) and map_size(local) == length(remaining) do
        {:ok, local}
      else
        {:error, :invalid_search_scope}
      end
    end
  end

  defp release_change(id, :publish, _, operation) do
    article(%{id: id, thread: :doc}, operation, :publish)
  end

  defp release_change(id, :delete, local, operation) do
    case Map.fetch(local, id) do
      {:ok, instance} -> recheck_bindings([instance], :doc, operation)
      :error -> article(%{id: id, thread: :doc}, operation, :withdraw)
    end
  end

  @doc "评论只推进自身修订，父级指标由当前统计回读。"
  def comment(%{thread: thread} = article, comment, operation, action) when thread in @threads do
    on_source(fn ->
      record(article, operation, action, comment.id)
    end)
  end

  def comment(_, _, _, _), do: {:ok, :disabled}

  @doc "模块切换仅登记站点级事件，后台分批处理。"
  def module_change(:enable, community, before, after_update, operation) do
    register_scope_change(community.id, operation, "module", fn thread ->
      previous = CMS.Communities.Enable.thread?(%{dashboard: before}, thread) == {:ok, thread}

      current =
        CMS.Communities.Enable.thread?(%{dashboard: after_update}, thread) == {:ok, thread}

      {previous, current}
    end)
  end

  def module_change(_, _, _, _, _), do: {:ok, :disabled}

  @doc "社区可读性变化影响每个原实例，后台对当前生命周期重新取证。"
  def community_visibility(community, before_public?, after_public?, operation) do
    register_scope_change(community.id, operation, "community", fn _ ->
      {before_public?, after_public?}
    end)
  end

  defp register_scope_change(community_id, operation, type, state) do
    on_source(fn ->
      Enum.reduce_while(@threads, {:ok, []}, fn thread, {:ok, ids} ->
        {previous, current} = state.(thread)

        if previous == current do
          {:cont, {:ok, ids}}
        else
          payload = %{
            community_id: community_id,
            operation_ref: operation,
            type: type,
            thread: Atom.to_string(thread),
            enabled: current,
            after_scope: "0"
          }

          meta = %EventHub.Meta{
            operation_ref: operation,
            occurred_at: DateTime.utc_now(:second),
            suboperation_ref: "0"
          }

          case EventHub.persist(
                 EventHub.registry!(),
                 :artiment_search_module,
                 1,
                 payload,
                 meta
               ) do
            {:ok, event} -> {:cont, {:ok, [event.id | ids]}}
            error -> {:halt, error}
          end
        end
      end)
    end)
  end

  @doc "审核最终状态按平台、站点或评论分别推进。"
  def review(%{target: %{thread: thread} = target, scope_key: scope}, operation)
      when thread in @threads do
    on_source(fn ->
      review_target(target, scope, operation)
    end)
  end

  def review(_, _), do: {:ok, :disabled}

  defp review_target(%Comment{article_id: id} = comment, _, operation) do
    comment(Repo.get!(Article, id), comment, operation, :review)
  end

  defp review_target(%Article{} = article, "platform", operation) do
    article(article, operation, :review)
  end

  defp review_target(%Article{} = article, "community:" <> id, operation) do
    with {community_id, ""} <- Integer.parse(id),
         %BindingInstance{} = instance <-
           Repo.one(
             from(i in BindingInstance,
               where:
                 i.article_id == ^article.id and i.community_id == ^community_id and
                   is_nil(i.closed_at)
             )
           ),
         {:ok, _} <-
           Revisions.record_in_transaction(operation, [
             %{
               target_type: :binding,
               article_id: article.id,
               thread: article.thread,
               action: :review,
               scope_ref: instance.id
             }
           ]),
         {:ok, rows} <- scope_keys(article, [instance], :active) do
      persist(rows, operation)
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_search_scope}
    end
  end

  @doc "物理清除前按刚关闭的原实例登记终局，页面交付无需现役行。"
  def close_docs(article_ids, operation) do
    on_source(fn ->
      Enum.reduce_while(article_ids, {:ok, []}, fn id, {:ok, ids} ->
        case binding(%{id: id, thread: :doc}, operation) do
          {:ok, events} -> {:cont, {:ok, events ++ ids}}
          error -> {:halt, error}
        end
      end)
    end)
  end

  @doc "仅从本次操作登记的实例开闭事实生成范围工作。"
  def binding(%{thread: thread} = article, operation, cause) when thread in @threads do
    on_source(fn ->
      instances =
        Repo.all(
          from(i in BindingInstance,
            where:
              i.article_id == ^article.id and
                (i.open_operation_ref == ^operation or i.close_operation_ref == ^operation),
            order_by: i.id,
            limit: 101
          )
        )

      changes =
        Enum.map(instances, fn instance ->
          action = if instance.close_operation_ref == operation, do: :close, else: :open

          %{
            target_type: :binding,
            article_id: article.id,
            thread: article.thread,
            scope_ref: instance.id,
            action: action
          }
        end)

      changes =
        if cause == :destroy do
          [
            %{
              target_type: :article,
              article_id: article.id,
              thread: article.thread,
              action: :destroy
            }
            | changes
          ]
        else
          changes
        end

      with {:ok, _} <- Revisions.record_in_transaction(operation, changes),
           {:ok, rows} <- scope_rows(article, instances) do
        persist(rows, operation)
      end
    end)
  end

  def binding(_, _, _), do: {:ok, :disabled}

  defp scope_rows(article, instances) do
    {active, closed} = Enum.split_with(instances, &is_nil(&1.closed_at))

    with {:ok, current} <- scope_keys(article, active, :active),
         {:ok, historical} <- scope_keys(article, closed, :closed) do
      {:ok, current ++ historical}
    end
  end

  defp scope_keys(_, [], _), do: {:ok, []}

  defp scope_keys(article, instances, mode) do
    keys = Enum.map(instances, &key(article, nil, &1.id))

    case mode do
      :active -> RevisionHistory.current_in_transaction(keys)
      :closed -> RevisionHistory.history_in_transaction(keys)
    end
  end

  defp record(article, operation, action, comment_id) do
    instances =
      Repo.all(
        from(i in BindingInstance,
          where: i.article_id == ^article.id and is_nil(i.closed_at),
          order_by: i.id,
          limit: 101
        )
      )

    with true <- length(instances) in 1..100,
         {:ok, _} <-
           Revisions.record_in_transaction(
             operation,
             changes(article, action, comment_id, instances)
           ),
         keys = Enum.map(instances, &key(article, comment_id, &1.id)),
         {:ok, rows} <- RevisionHistory.current_in_transaction(keys) do
      persist(rows, operation)
    else
      false -> {:error, :invalid_search_scope}
      error -> error
    end
  end

  defp changes(article, action, nil, instances) do
    target = %{
      target_type: :article,
      article_id: article.id,
      thread: article.thread,
      action: action
    }

    if action == :create do
      [
        target
        | Enum.map(
            instances,
            &(%{target | target_type: :binding, action: :open} |> Map.put(:scope_ref, &1.id))
          )
      ]
    else
      [target]
    end
  end

  defp changes(article, action, id, _) do
    [
      %{
        target_type: :comment,
        article_id: article.id,
        thread: article.thread,
        action: action,
        comment_id: id
      }
    ]
  end

  defp key(article, nil, scope), do: {:article, article.thread, article.id, scope}
  defp key(article, id, scope), do: {:comment, article.thread, Integer.to_string(id), scope}

  @doc "按已锁定的实际绑定批量推进资格变化。"
  def recheck_module(instances, thread, operation) when thread in @threads do
    recheck_bindings(instances, thread, operation)
  end

  defp recheck_bindings(instances, thread, operation) do
    changes =
      Enum.map(instances, fn row ->
        %{
          target_type: :binding,
          article_id: row.article_id,
          thread: thread,
          action: :review,
          scope_ref: row.id
        }
      end)

    keys = Enum.map(instances, &{:article, thread, &1.article_id, &1.id})

    with {:ok, _} <- Revisions.record_in_transaction(operation, changes),
         {:ok, rows} <- RevisionHistory.current_in_transaction(keys) do
      persist(rows, operation)
    end
  end

  defp persist(rows, operation) do
    registry = EventHub.registry!()
    time = DateTime.utc_now(:second)

    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, ids} ->
      payload = SourceEvents.payload(row)

      meta = %EventHub.Meta{
        operation_ref: operation,
        suboperation_ref: Integer.to_string(row.scope_ref),
        occurred_at: time
      }

      case EventHub.persist(registry, :artiment_search_source, 1, payload, meta) do
        {:ok, event} -> {:cont, {:ok, [event.id | ids]}}
        error -> {:halt, error}
      end
    end)
  end
end
