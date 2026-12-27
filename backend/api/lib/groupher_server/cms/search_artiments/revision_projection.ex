defmodule GroupherServer.CMS.SearchArtiments.RevisionProjection do
  @moduledoc """
  来源投影事务。调用方持有完整领域准入，提交前重取选版、资格和修订。

      原实例 -> 来源锁 -> CMS.documents -> 证据核验 -> 原子写入
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias CMS.Articles.{BindingInstances, MutationLock}
  alias CMS.Model.{ArticleBinding, BindingInstance, SearchRevisionStep}
  alias CMS.SearchArtiments.{Documents, RevisionHistory}

  @revision_fields [:article_revision, :binding_revision, :resource_revision]
  @page_size 100

  @doc "按原文章和实例修订校验每页，过期范围不写入或继续展开。"
  def receive_scope_in_transaction({:article, thread, _, scope} = key, expected, cursor)
      when thread in [:post, :blog, :changelog, :doc] do
    with {:ok, ctx} <- context([scope], [key]),
         {:ok, keys} <-
           Documents.scan_keys(%{scope_ref: scope, limit: @page_size, after: cursor}, ctx),
         {:ok, :pass} <- lock_comments(keys),
         {:ok, [parent]} <- RevisionHistory.current_in_transaction([key]) do
      current = Map.take(parent, @revision_fields)

      cond do
        current == expected -> receive_page(keys, ctx)
        Enum.all?(@revision_fields, &(current[&1] >= Map.fetch!(expected, &1))) -> {:ok, nil}
        true -> {:error, :revision_not_available}
      end
    else
      {:error, :scope_mismatch} ->
        with {:ok, [row]} <- closed_in_transaction([key]),
             {:ok, :superseded} <- apply_revision(row, expected, :superseded_only) do
          {:ok, nil}
        end

      error ->
        error
    end
  end

  @doc "仅按原关闭证据枚举终局，不使用新物理绑定或现役评论。"
  def receive_closed_scope_in_transaction({:article, thread, _, scope} = key, expected, cursor)
      when thread in [:post, :blog, :changelog, :doc] do
    with {:ok, [parent]} <- RevisionHistory.history_in_transaction([key]),
         true <- Map.take(parent, @revision_fields) == expected,
         %BindingInstance{} = instance <- Repo.get(BindingInstance, scope),
         source = Map.take(instance, [:physical_binding_id, :community_ref, :article_id]),
         ctx = %Search.Ctx{
           registry: %{},
           entry: :index,
           purpose: :index,
           actor: nil,
           communities: [instance.community_ref],
           index_scopes: %{scope => Map.put(source, :thread, thread)}
         },
         page = %{scope_ref: scope, limit: @page_size, after: cursor},
         {:ok, keys} <- RevisionHistory.scan_closed_in_transaction(page, ctx) do
      receive_page(keys, :closed)
    else
      false -> {:error, :revision_not_available}
      nil -> {:error, :scope_mismatch}
      error -> error
    end
  end

  defp receive_page([], _), do: {:ok, nil}

  defp receive_page(keys, ctx) do
    result = if ctx == :closed, do: closed_in_transaction(keys), else: verify_current(keys, ctx)

    with {:ok, rows} <- result,
         {:ok, _} <- Search.persist_documents(rows) do
      {:ok, if(length(keys) == @page_size, do: List.last(keys))}
    end
  end

  @doc "在领取事务中只确认事件所指修订；已被权威来源替代的事件不写索引。"
  def receive_in_transaction(key, :current, expected) do
    case current_in_transaction([key]) do
      {:ok, [row]} ->
        apply_revision(row, expected, :current)

      {:error, :scope_mismatch} ->
        with {:ok, [row]} <- closed_in_transaction([key]) do
          apply_revision(row, expected, :superseded_only)
        end

      error ->
        error
    end
  end

  def receive_in_transaction(key, :closed, expected) do
    with {:ok, [row]} <- closed_in_transaction([key]) do
      apply_revision(row, expected, :closed)
    end
  end

  defp apply_revision(row, expected, mode) do
    current = Map.take(row, @revision_fields)

    cond do
      current == expected and mode != :superseded_only ->
        with {:ok, _} <- Search.persist_documents([row]), do: {:ok, :applied}

      current != expected and
          Enum.all?(@revision_fields, &(current[&1] >= Map.fetch!(expected, &1))) ->
        {:ok, :superseded}

      true ->
        {:error, :revision_not_available}
    end
  end

  @doc "当前证据变化时拒绝整批，禁止提交调用方传入的历史内容。"
  def persist_current_in_transaction(keys, expected) do
    with {:ok, rows} <- current_in_transaction(keys),
         true <- rows == expected do
      Search.persist_documents(rows)
    else
      false -> {:error, :stale_revision}
      error -> error
    end
  end

  @doc "只接受已关闭实例的完整历史键。"
  def persist_closed_in_transaction(keys) do
    with {:ok, rows} <- closed_in_transaction(keys) do
      Search.persist_documents(rows)
    end
  end

  @doc "从已关闭实例的历史凭据重建无正文的终局行。"
  def closed_in_transaction(keys) do
    with {:ok, evidence} <- RevisionHistory.history_in_transaction(keys) do
      {:ok, Enum.map(evidence, &document(&1, %{state: :deleted}))}
    end
  end

  @doc "在来源事务中重新生成当前文档，缺失或错误选版使整批失败。"
  def current_in_transaction(keys) do
    with {:ok, refs} <- RevisionHistory.validate(keys),
         {:ok, ctx} <- context(refs, keys) do
      verify_current(keys, ctx)
    end
  end

  @doc "仅供已停写的索引重建使用；与增量投影共用修订和内容校验。"
  def rebuild_current_in_transaction(keys, %Search.Ctx{entry: :index, purpose: :index} = ctx) do
    verify_current(keys, ctx)
  end

  defp verify_current(keys, ctx) do
    with {:ok, evidence} <- RevisionHistory.current_in_transaction(keys),
         {:ok, rows} <- Documents.documents(keys, ctx),
         {:ok, steps} <- proofs(evidence) do
      checked = Enum.zip_with(evidence, rows, &verify(&1, &2, steps))

      if length(checked) == length(keys) and Enum.all?(checked, &is_map/1) do
        {:ok, checked}
      else
        {:error, :source_mismatch}
      end
    end
  end

  defp context(refs, keys) do
    instances = Repo.all(from(i in BindingInstance, where: i.id in ^refs and is_nil(i.closed_at)))
    pairs = Enum.map(instances, &{&1.article_id, &1.community_id})
    physical = Enum.map(instances, & &1.physical_binding_id)

    with true <- length(instances) == length(refs),
         {:ok, :pass} <- MutationLock.admit_pairs(pairs),
         bindings = Repo.all(from(b in ArticleBinding, where: b.id in ^physical)),
         {:ok, active} <- BindingInstances.resolve_active_scopes_in_transaction(bindings),
         true <- MapSet.new(active) == MapSet.new(instances),
         {:ok, :pass} <- lock_comments(keys) do
      threads = Map.new(keys, fn {_, thread, _, ref} -> {ref, thread} end)

      scopes =
        Map.new(active, fn row ->
          scope = Map.take(row, [:physical_binding_id, :community_ref, :article_id])
          {row.id, Map.put(scope, :thread, Map.fetch!(threads, row.id))}
        end)

      {:ok,
       %Search.Ctx{
         registry: %{},
         entry: :index,
         purpose: :index,
         actor: nil,
         communities: Enum.map(active, & &1.community_ref),
         index_scopes: scopes
       }}
    else
      false -> {:error, :scope_mismatch}
      error -> error
    end
  end

  defp lock_comments(keys) do
    ids = for {:comment, _, id, _} <- keys, do: String.to_integer(id)

    ids
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce_while({:ok, :pass}, fn id, _ ->
      case MutationLock.lock_comment(id, :shared) do
        {:ok, :pass} = result -> {:cont, result}
        error -> {:halt, error}
      end
    end)
  end

  defp proofs(rows) do
    targets =
      Enum.flat_map(rows, fn row ->
        [
          {:article, row.article_id, row.article_revision},
          {:binding, Integer.to_string(row.scope_ref), row.binding_revision},
          {row.type, row.resource_ref, row.resource_revision}
        ]
      end)
      |> Enum.uniq()

    condition =
      Enum.reduce(targets, dynamic(false), fn {type, id, revision}, acc ->
        dynamic(
          [s],
          ^acc or (s.target_type == ^type and s.target_ref == ^id and s.revision == ^revision)
        )
      end)

    steps = Repo.all(from(s in SearchRevisionStep, where: ^condition))

    if length(steps) == length(targets) do
      {:ok, Map.new(steps, &{{&1.target_type, &1.target_ref}, &1})}
    else
      {:error, :missing_revision}
    end
  end

  defp verify(row, content, steps) do
    parent = Map.fetch!(steps, {:article, row.article_id})
    scope = Map.fetch!(steps, {:binding, Integer.to_string(row.scope_ref)})
    resource = Map.fetch!(steps, {row.type, row.resource_ref})
    identity = [:type, :thread, :resource_ref, :scope_ref, :article_id, :community_ref]

    if Map.take(content, identity) == Map.take(row, identity) and
         Enum.all?(
           [parent, scope, resource],
           &(&1.article_id == row.article_id and &1.thread == row.thread)
         ) and
         valid_content?(content, parent, scope, resource) do
      document(row, content)
    end
  end

  defp valid_content?(%{state: :deleted}, _, _, resource), do: resource.state == :deleted
  defp valid_content?(_, _, _, %{state: :deleted}), do: false
  defp valid_content?(%{state: :withdrawn}, _, _, _), do: true

  defp valid_content?(
         %{state: :active} = content,
         %{state: :live},
         %{state: :live},
         %{state: :live} = resource
       ) do
    case content.type do
      :article ->
        content.snapshot_id == resource.snapshot_id

      :comment ->
        content.body_version == resource.body_version and content.body_hash == resource.body_hash
    end
  end

  defp valid_content?(_, _, _, _), do: false

  defp document(row, content) do
    row |> Map.drop([:close_operation_ref, :close_reason]) |> Map.merge(content)
  end
end
