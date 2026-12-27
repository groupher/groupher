defmodule GroupherServer.CMS.SearchArtiments.SourceJoint do
  @moduledoc """
  测试构建显式开启的 Post 来源事务。只记录权威变化和影响范围，正文留给领取端。

      命令最终状态 -> 修订 -> 原实例范围 -> EventHub 待派发事实
  """

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc "记录本次实例变化。"
  def binding(article, operation), do: binding(article, operation, :binding)

  if @test_build do
    import Ecto.Query
    alias GroupherServer.{CMS, EventHub, Repo}
    alias CMS.Model.BindingInstance
    alias CMS.SearchArtiments.{Revisions, RevisionHistory, SourceEvents}

    @doc "只在受控测试事务中启用，不接管默认生产装配。"
    def enabled?, do: Application.get_env(:groupher_server, :search_source_joint, false)

    @doc "在原命令完成阶段登记一次目标修订。"
    def article(%{thread: :post} = article, operation, action) do
      if enabled?() do
        record(article, operation, action, nil)
      else
        {:ok, :disabled}
      end
    end

    def article(_, _, _), do: {:ok, :disabled}

    @doc "评论只推进自身修订，父级指标由当前统计回读。"
    def comment(%{thread: :post} = article, comment, operation, action) do
      if enabled?() do
        record(article, operation, action, comment.id)
      else
        {:ok, :disabled}
      end
    end

    def comment(_, _, _, _), do: {:ok, :disabled}

    @doc "仅从本次操作登记的实例开闭事实生成范围工作。"
    def binding(%{thread: :post} = article, operation, cause) do
      if enabled?() do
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
              thread: :post,
              scope_ref: instance.id,
              action: action
            }
          end)

        changes =
          if cause == :destroy do
            [
              %{target_type: :article, article_id: article.id, thread: :post, action: :destroy}
              | changes
            ]
          else
            changes
          end

        with {:ok, _} <- Revisions.record_in_transaction(operation, changes),
             {:ok, rows} <- scope_rows(article, instances) do
          persist(rows, operation)
        end
      else
        {:ok, :disabled}
      end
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
      target = %{target_type: :article, article_id: article.id, thread: :post, action: action}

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
          thread: :post,
          action: action,
          comment_id: id
        }
      ]
    end

    defp key(article, nil, scope), do: {:article, :post, article.id, scope}
    defp key(_, id, scope), do: {:comment, :post, Integer.to_string(id), scope}

    defp persist(rows, operation) do
      registry = SourceEvents.registry!()
      time = DateTime.utc_now(:second)

      Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, ids} ->
        payload = SourceEvents.payload(row)

        meta = %EventHub.Meta{
          operation_ref: operation,
          suboperation_ref: Integer.to_string(row.scope_ref),
          occurred_at: time
        }

        case EventHub.persist(registry, :post_search_source, 1, payload, meta) do
          {:ok, event} -> {:cont, {:ok, [event.id | ids]}}
          error -> {:halt, error}
        end
      end)
    end
  else
    def article(_, _, _), do: {:ok, :disabled}
    def comment(_, _, _, _), do: {:ok, :disabled}
    def binding(_, _, _), do: {:ok, :disabled}
  end
end
