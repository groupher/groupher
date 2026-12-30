defmodule GroupherServer.CMS.Articles.BindingInstances do
  @moduledoc """
  由绑定写入方在原事务内维护连续范围。调用方先取得社区及文章准入，
  在物理行变更前关闭原实例，变更后显式登记新实例。任何错误必须使外层事务回滚。

      物理绑定 -> 连续实例 -> 原范围与终止凭据

  CMS 创建、发布、迁移和删除命令在业务事务中维护或核验实例。读取不会补建实例，历史读取不授予访问权限。
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo, Subs}
  alias CMS.Model.{ArticleBinding, BindingInstance, Community}

  @doc "为刚创建或迁入的物理行登记实例。相同操作只返回原活动实例。"
  @spec open_in_transaction(ArticleBinding.t(), Ecto.UUID.t()) ::
          {:ok, BindingInstance.t()} | {:error, term()}
  def open_in_transaction(%ArticleBinding{} = binding, operation_ref) do
    with {:ok, operation_ref} <- operation(operation_ref),
         {:ok, [{_, ref}]} <- lock_bindings([binding], :write) do
      instance = %BindingInstance{
        article_id: binding.article_id,
        community_id: binding.community_id,
        community_ref: ref,
        physical_binding_id: binding.id,
        opened_at: DateTime.utc_now(:second),
        open_operation_ref: operation_ref
      }

      case Repo.get_by(BindingInstance,
             physical_binding_id: binding.id,
             open_operation_ref: operation_ref
           ) do
        nil -> insert_instance(instance)
        original -> replay_open(original, instance)
      end
    end
  end

  @doc "批量核验已授权的物理行、目标与社区，按输入顺序返回逻辑实例。"
  @spec resolve_active_scopes_in_transaction([ArticleBinding.t()]) ::
          {:ok, [BindingInstance.t()]} | {:error, term()}
  def resolve_active_scopes_in_transaction(bindings) when is_list(bindings) do
    with {:ok, locked} <- lock_bindings(bindings, :read) do
      ids = Enum.map(bindings, & &1.id)

      active =
        Repo.all(
          from(i in BindingInstance,
            where: i.physical_binding_id in ^ids and is_nil(i.closed_at)
          )
        )
        |> Map.new(&{&1.physical_binding_id, &1})

      resolve(locked, active)
    end
  end

  @doc "校验同一社区内全部目标的现行绑定，缺少任一物理行或逻辑实例时拒绝。"
  def verify_community_bindings_in_transaction(community_id, article_ids) do
    with {:ok, :pass} <- transaction() do
      bindings =
        Repo.all(
          from(b in ArticleBinding,
            where: b.community_id == ^community_id and b.article_id in ^article_ids,
            order_by: b.id
          )
        )

      if MapSet.new(bindings, & &1.article_id) == MapSet.new(article_ids) do
        case resolve_active_scopes_in_transaction(bindings) do
          {:ok, _} -> {:ok, :verified}
          error -> error
        end
      else
        {:error, :binding_scope_mismatch}
      end
    end
  end

  @doc "清理前按已锁定的完整物理集合结束实例。没有绑定的范围无需关闭。"
  def close_for_purge_in_transaction(bindings, operation_ref) do
    with {:ok, operation_ref} <- operation(operation_ref),
         {:ok, instances} <- resolve_active_scopes_in_transaction(bindings) do
      case instances do
        [] ->
          {:ok, :empty}

        _ ->
          case close_in_transaction(instances, operation_ref, :purge) do
            {:ok, {:closed, _}} -> {:ok, :closed}
            {:ok, {:replayed, _}} -> {:error, :binding_instance_closed}
            error -> error
          end
      end
    end
  end

  @doc "将已核验的实例投影为提及、订阅及消息共用的范围身份。"
  @spec scope(BindingInstance.t()) :: {:ok, map()} | {:error, term()}
  def scope(%BindingInstance{id: id})
      when is_integer(id) and id in 1..9_223_372_036_854_775_807 do
    {:ok, %{scope_type: :binding, scope_ref: id}}
  end

  def scope(_), do: {:error, :invalid_scope_ref}

  @doc "按原逻辑身份读取活动或已终止实例。调用方另行核验访问权限。"
  @spec history(pos_integer()) :: {:ok, BindingInstance.t()} | {:error, term()}
  def history(scope_ref)
      when is_integer(scope_ref) and scope_ref in 1..9_223_372_036_854_775_807 do
    case Repo.get(BindingInstance, scope_ref) do
      nil -> {:error, :binding_instance_not_found}
      instance -> {:ok, instance}
    end
  end

  def history(_), do: {:error, :invalid_scope_ref}

  @doc """
  按原实例关闭。只有 :closed 允许在同一事务执行对应物理写入。
  :replayed 仅返回历史终局。空集和新旧混批拒绝执行。
  """
  @spec close_in_transaction([BindingInstance.t()], Ecto.UUID.t(), atom()) ::
          {:ok, {:closed | :replayed, [BindingInstance.t()]}} | {:error, term()}
  def close_in_transaction(instances, operation_ref, reason)
      when is_list(instances) and reason in [:move, :merge, :unbind, :purge] do
    with {:ok, operation_ref} <- operation(operation_ref),
         {:ok, current} <- current_instances(instances),
         {:ok, status} <- closure_status(current, operation_ref, reason) do
      case status do
        :replayed -> {:ok, {:replayed, current}}
        :closed -> close_active(current, operation_ref, reason)
      end
    end
  end

  def close_in_transaction(_, _, _), do: {:error, :invalid_binding_closure}

  defp operation(ref) do
    with {:ok, :pass} <- transaction(), {:ok, uuid} <- Ecto.UUID.cast(ref) do
      {:ok, uuid}
    else
      :error -> {:error, :invalid_operation_ref}
      error -> error
    end
  end

  defp transaction do
    if Repo.in_transaction?(), do: {:ok, :pass}, else: {:error, :transaction_required}
  end

  defp lock_bindings(bindings, mode) do
    with {:ok, :pass} <- transaction() do
      ids = Enum.map(bindings, & &1.id)

      rows = from(b in ArticleBinding, where: b.id in ^ids, order_by: b.id)

      query =
        case mode do
          :write -> from(b in rows, lock: "FOR UPDATE")
          :read -> from(b in rows, lock: "FOR SHARE")
        end

      physical = Repo.all(query)
      community_ids = physical |> Enum.map(& &1.community_id) |> Enum.uniq()
      refs = Repo.all(from(c in Community, where: c.id in ^community_ids, select: {c.id, c.ref}))
      refs = Map.new(refs)
      current = Map.new(physical, fn row -> {row.id, {row, refs[row.community_id]}} end)

      if Enum.all?(bindings, fn binding ->
           case current[binding.id] do
             {row, ref} when is_binary(ref) ->
               row.article_id == binding.article_id and row.community_id == binding.community_id

             _ ->
               false
           end
         end) do
        {:ok, Enum.map(ids, &Map.fetch!(current, &1))}
      else
        {:error, :binding_scope_mismatch}
      end
    end
  end

  defp insert_instance(instance) do
    case Repo.insert(instance, on_conflict: :nothing, returning: true) do
      {:ok, %BindingInstance{id: nil}} -> {:error, :binding_instance_conflict}
      result -> result
    end
  end

  defp replay_open(original, expected) do
    cond do
      identity(original) != identity(expected) -> {:error, :binding_instance_conflict}
      not is_nil(original.closed_at) -> {:error, :binding_instance_closed}
      true -> {:ok, original}
    end
  end

  defp resolve(locked, active) do
    instances = Enum.map(locked, fn {binding, _} -> active[binding.id] end)

    if Enum.zip(locked, instances)
       |> Enum.all?(fn
         {{binding, ref}, %BindingInstance{} = instance} ->
           instance.article_id == binding.article_id and
             instance.community_id == binding.community_id and
             instance.community_ref == ref

         _ ->
           false
       end) do
      {:ok, instances}
    else
      {:error, :binding_instance_unverified}
    end
  end

  defp current_instances(instances) do
    ids = Enum.map(instances, & &1.id)
    rows = Repo.all(from(i in BindingInstance, where: i.id in ^ids)) |> Map.new(&{&1.id, &1})

    if length(ids) == map_size(rows) and
         Enum.all?(instances, fn instance ->
           Map.has_key?(rows, instance.id) and identity(rows[instance.id]) == identity(instance)
         end) do
      {:ok, Enum.map(ids, &Map.fetch!(rows, &1))}
    else
      {:error, :binding_instance_conflict}
    end
  end

  defp identity(instance) do
    {instance.article_id, instance.community_id, instance.community_ref,
     instance.physical_binding_id, instance.open_operation_ref}
  end

  defp closure_status([], _, _), do: {:error, :invalid_binding_closure}

  defp closure_status(current, operation_ref, reason) do
    {pending, closed} = Enum.split_with(current, &is_nil(&1.closed_at))

    cond do
      closed == [] ->
        {:ok, :closed}

      Enum.any?(closed, &(&1.close_operation_ref != operation_ref or &1.close_reason != reason)) ->
        {:error, :binding_instance_closed}

      pending == [] ->
        {:ok, :replayed}

      true ->
        {:error, :mixed_binding_closure}
    end
  end

  defp close_active(instances, operation_ref, reason) do
    with {:ok, :verified} <- verify_active(instances),
         {:ok, :verified} <- verify_closure_operation(instances, operation_ref),
         {:ok, :closed} <- close(instances, operation_ref, reason),
         {:ok, closed} <- current_instances(instances),
         {:ok, _} <- Subs.recheck_closed_post_bindings_in_transaction(closed, operation_ref),
         {:ok, _} <- CMS.Articles.PostDirectEvents.closed(closed, operation_ref),
         {:ok, _} <- CMS.Articles.FirstMention.closed(closed, operation_ref),
         {:ok, _} <- CMS.Articles.EditMention.closed(closed, operation_ref),
         {:ok, _} <- CMS.Interactions.InboxOrigin.closed(closed),
         {:ok, _} <- CMS.Comments.NoticeFact.closed(closed, operation_ref) do
      {:ok, {:closed, closed}}
    end
  end

  defp verify_closure_operation(instances, operation_ref) do
    scopes = MapSet.new(instances, &{&1.article_id, &1.community_id})

    article_ids = Enum.map(instances, & &1.article_id)

    previous =
      Repo.all(
        from(i in BindingInstance,
          where: i.article_id in ^article_ids and i.close_operation_ref == ^operation_ref,
          select: {i.article_id, i.community_id}
        )
      )

    if Enum.any?(previous, &MapSet.member?(scopes, &1)) do
      {:error, :binding_instance_conflict}
    else
      {:ok, :verified}
    end
  end

  defp verify_active(instances) do
    bindings =
      Enum.map(instances, fn instance ->
        %ArticleBinding{
          id: instance.physical_binding_id,
          article_id: instance.article_id,
          community_id: instance.community_id
        }
      end)

    with {:ok, locked} <- lock_bindings(bindings, :write) do
      if Enum.zip(locked, instances)
         |> Enum.all?(fn {{_, ref}, i} -> ref == i.community_ref end) do
        {:ok, :verified}
      else
        {:error, :binding_scope_mismatch}
      end
    end
  end

  defp close(instances, operation_ref, reason) do
    ids = Enum.map(instances, & &1.id)
    query = from(i in BindingInstance, where: i.id in ^ids and is_nil(i.closed_at))

    {count, _} =
      Repo.update_all(query,
        set: [
          closed_at: DateTime.utc_now(:second),
          close_operation_ref: operation_ref,
          close_reason: reason
        ]
      )

    if count == length(ids), do: {:ok, :closed}, else: {:error, :binding_instance_conflict}
  end
end
