defmodule GroupherServer.CMS.Articles.Tags.MatchFacts do
  @moduledoc """
  在显式隔离事务中记录真实标签赋值。记录从首次观测开始，不能证明未接入写入口的覆盖。

      Assignment -> 活动绑定锁 -> 旧标签和新标签观察
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticlePublic, BindingInstance, BindingMatchFact}

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc "在读旧标签之前锁定当前实例。"
  def lock(binding) do
    if @test_build and binding.thread == :post and
         Application.get_env(:groupher_server, :isolated_tag_match_facts, false) do
      case Repo.one(
             from(i in BindingInstance,
               where:
                 i.physical_binding_id == ^binding.id and i.article_id == ^binding.article_id and
                   i.community_id == ^binding.community_id and is_nil(i.closed_at),
               lock: "FOR UPDATE"
             )
           ) do
        nil -> {:ok, :unverified}
        instance -> {:ok, instance}
      end
    else
      {:ok, :disabled}
    end
  end

  @doc "保存同一操作的前置基线和变更结果。已知缺口不续写。"
  def record(%BindingInstance{} = instance, old_tags, tags, operation) do
    previous = values(old_tags)
    current = values(tags)

    with false <- previous == current,
         {:ok, operation} <- Ecto.UUID.cast(operation) do
      record_change(instance, previous, current, operation)
    else
      true -> {:ok, :unchanged}
      :error -> {:ok, :unverified}
    end
  end

  def record(status, _, _, _) when status in [:disabled, :unverified], do: {:ok, status}

  defp record_change(instance, previous, current, operation) do
    latest =
      Repo.one(
        from(f in BindingMatchFact,
          where: f.instance_id == ^instance.id,
          order_by: [desc: f.revision],
          limit: 1
        )
      )

    snapshot =
      Repo.one(
        from(p in ArticlePublic,
          where: p.article_id == ^instance.article_id,
          select: p.snapshot_id
        )
      )

    attrs = %{
      instance_id: instance.id,
      operation_ref: operation,
      occurred_at: DateTime.utc_now(:second),
      snapshot_id: snapshot
    }

    case latest do
      nil ->
        with {:ok, _} <- insert(attrs, 1, 0, "baseline", previous) do
          insert(attrs, 2, 1, "tags", current)
        end

      %BindingMatchFact{tags: ^previous, snapshot_id: ^snapshot, type: type, revision: revision}
      when type in ["baseline", "tags"] ->
        insert(attrs, revision + 1, 1, "tags", current)

      _ ->
        {:ok, :unverified}
    end
  end

  defp values(tags) do
    tags
    |> Enum.sort_by(& &1.id)
    |> Enum.map(&%{"id" => &1.id, "slug" => &1.slug})
  end

  defp insert(attrs, revision, step, type, tags) do
    Repo.insert(
      struct!(
        BindingMatchFact,
        Map.merge(attrs, %{
          revision: revision,
          operation_index: step,
          type: type,
          tags: tags
        })
      )
    )
  end
end
