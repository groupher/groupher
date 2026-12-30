defmodule GroupherServer.CMS.Articles.Numbering do
  @moduledoc """
  Allocates Community-wide public numbers for ArticleBinding bindings.

      Publish / Mirror / Move
        -> lock Community counter
        -> ArticleBinding.inner_id
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, CommunityInnerIdCounter}

  @doc "Assigns the next Community-wide number to an ArticleBinding binding."
  @spec assign_binding_inner_id(ArticleBinding.t()) ::
          {:ok, ArticleBinding.t()} | {:error, term()}
  def assign_binding_inner_id(%ArticleBinding{inner_id: inner_id} = binding)
      when is_integer(inner_id) do
    {:ok, binding}
  end

  def assign_binding_inner_id(%ArticleBinding{} = binding) do
    with {:ok, _counter} <- ensure_community_counter(binding.community_id),
         %CommunityInnerIdCounter{} = counter <- lock_community_counter(binding.community_id),
         {:ok, _counter} <- advance_community_counter(counter),
         {:ok, binding} <-
           binding
           |> ArticleBinding.changeset(%{inner_id: counter.next_inner_id})
           |> Repo.update() do
      {:ok, binding}
    else
      nil -> {:error, :community_inner_id_counter_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "同一社区已锁定的绑定按文章 ID 分配连续编号，返回顺序与输入一致。"
  def assign_binding_inner_ids([]), do: {:ok, []}

  def assign_binding_inner_ids([%ArticleBinding{community_id: community_id} | _] = bindings) do
    ids = Enum.map(bindings, & &1.article_id)

    cond do
      not Repo.in_transaction?() ->
        {:error, :transaction_required}

      length(ids) != length(Enum.uniq(ids)) or
          not Enum.all?(bindings, fn binding ->
            match?(%ArticleBinding{community_id: ^community_id, thread: :doc}, binding) and
              is_integer(binding.id) and is_binary(binding.article_id)
          end) ->
        {:error, :invalid_doc_binding}

      true ->
        pending = bindings |> Enum.filter(&is_nil(&1.inner_id)) |> Enum.sort_by(& &1.article_id)
        assign_pending(community_id, bindings, pending)
    end
  end

  defp assign_pending(_, bindings, []), do: {:ok, bindings}

  defp assign_pending(community_id, bindings, pending) do
    with {:ok, _} <- ensure_community_counter(community_id),
         %CommunityInnerIdCounter{} = counter <- lock_community_counter(community_id),
         {:ok, _} <- advance_community_counter(counter, length(pending)) do
      updates =
        Enum.with_index(pending, counter.next_inner_id)
        |> Enum.map(fn {binding, number} ->
          %{id: binding.id, article_id: binding.article_id, inner_id: number}
        end)

      query =
        from(b in ArticleBinding,
          join: u in values(updates, %{id: :id, article_id: Ecto.UUID, inner_id: :integer}),
          on: b.id == u.id and b.article_id == u.article_id,
          where: b.community_id == ^community_id and b.thread == :doc and is_nil(b.inner_id),
          update: [set: [inner_id: u.inner_id, updated_at: ^DateTime.utc_now(:second)]],
          select: b
        )

      case Repo.update_all(query, []) do
        {count, rows} when count == length(pending) ->
          assigned = Map.new(rows, &{&1.id, &1})
          {:ok, Enum.map(bindings, &Map.get(assigned, &1.id, &1))}

        _ ->
          {:error, :invalid_doc_binding}
      end
    else
      nil -> {:error, :community_inner_id_counter_not_found}
      {:error, _} = error -> error
    end
  end

  defp ensure_community_counter(community_id) do
    %CommunityInnerIdCounter{}
    |> CommunityInnerIdCounter.changeset(%{community_id: community_id, next_inner_id: 1})
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:community_id])
  end

  defp lock_community_counter(community_id) do
    CommunityInnerIdCounter
    |> where([counter], counter.community_id == ^community_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp advance_community_counter(counter, count \\ 1) do
    counter
    |> CommunityInnerIdCounter.changeset(%{next_inner_id: counter.next_inner_id + count})
    |> Repo.update()
  end
end
