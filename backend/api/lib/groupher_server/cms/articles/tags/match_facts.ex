defmodule GroupherServer.CMS.Articles.Tags.MatchFacts do
  @moduledoc """
  按原绑定实例保留首发基线和标签变化。缺少首发证明的观察不能证明连续覆盖。

      Assignment -> 活动绑定锁 -> 旧标签和新标签观察
  """

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Model.{ArticlePublic, BindingInstance, BindingMatchFact}

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc "首发在标签写入完成后冻结基线，编辑沿用原实例并核对上次标签全集。"
  def selection(fact, selection, %GroupherServer.EventHub.Event{} = event) do
    with %BindingInstance{closed_at: nil} = instance <- Repo.get(BindingInstance, fact.scope_ref),
         %CMS.Model.ArticleBinding{} = binding <-
           Repo.get(CMS.Model.ArticleBinding, instance.physical_binding_id),
         {:ok, tags} <- CMS.Articles.Bindings.Tags.list(binding) do
      attrs = %{
        instance_id: instance.id,
        event_id: event.id,
        actor_id: selection.actor_id,
        rule_boundary: event.payload.boundary,
        post_generation: fact.post_generation,
        private_boundary: event.payload[:private_boundary],
        operation_ref: selection.operation_ref,
        occurred_at: selection.occurred_at,
        snapshot_id: selection.after_snapshot_id
      }

      current = values(tags)

      case latest(instance.id) do
        nil
        when fact.selection_operation_ref == selection.operation_ref and
               fact.selection_ref == selection.after_snapshot_id ->
          insert(attrs, 1, 0, "baseline", current)

        %BindingMatchFact{tags: ^current, revision: revision, type: type}
        when type in ["baseline", "publish", "tags"] ->
          if instance.tag_revision == revision and covered?(instance.id, fact) do
            insert(attrs, revision + 1, 1, "publish", current)
          else
            {:ok, :unverified}
          end

        _ ->
          invalidate(instance)
      end
    else
      {:error, _} = error -> error
      _ -> {:ok, :unverified}
    end
  end

  def selection(_, _, :disabled), do: {:ok, :disabled}

  @doc "原首发、当前绑定、持久水位及选版和标签来源必须同时成立。"
  def history(ref) do
    with true <- Repo.in_transaction?(),
         {:ok, %{post_topics: true} = registry} <- EventHub.live_registry(:post_subscriptions),
         %CMS.Model.PostPublication{} = fact <- Repo.get(CMS.Model.PostPublication, ref),
         %BindingInstance{closed_at: nil, tag_revision: head} = instance <-
           Repo.get(BindingInstance, fact.scope_ref),
         true <- is_integer(head) and head > 0 and head <= 256,
         true <-
           instance.article_id == fact.target_ref and instance.community_ref == fact.community_ref and
             instance.physical_binding_id == fact.physical_binding_id,
         true <- covered?(instance.id, fact),
         %CMS.Model.ArticleBinding{} = binding <-
           Repo.get(CMS.Model.ArticleBinding, instance.physical_binding_id),
         {:ok, tags} <- CMS.Articles.Bindings.Tags.list(binding),
         %ArticlePublic{} = public <- Repo.get(ArticlePublic, fact.target_ref),
         rows <- rows(instance.id, head),
         true <- length(rows) == head,
         {%BindingMatchFact{snapshot_id: snapshot, tags: current}, _} <- List.last(rows),
         true <- snapshot == public.snapshot_id and current == values(tags),
         {:ok, verified} <- verified_rows(registry, fact, rows) do
      {:ok, %{head: head, rows: verified}}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp rows(id, head) do
    Repo.all(
      from(f in BindingMatchFact,
        join: e in EventHub.Model.Event,
        on: e.id == f.event_id,
        where: f.instance_id == ^id,
        order_by: f.revision,
        limit: ^(head + 1),
        select: {f, e}
      )
    )
  end

  defp verified_rows(registry, fact, rows) do
    rows
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {{row, event}, revision}, {:ok, acc} ->
      with true <- row.revision == revision,
           {:ok, source} <- EventHub.verify_source(registry, event),
           true <-
             source.meta.operation_ref == row.operation_ref and
               source.meta.occurred_at == row.occurred_at,
           true <-
             source.payload.publication_ref == fact.occurrence_ref and
               source.payload.scope_ref == row.instance_id and
               source.payload.selection_ref == row.snapshot_id,
           true <-
             source.payload.boundary == row.rule_boundary and
               row.post_generation == fact.post_generation,
           true <- source.payload[:private_boundary] == row.private_boundary,
           true <- valid_event?(row, source) do
        type =
          %{"baseline" => "publication", "publish" => "selection", "tags" => "tags"}[row.type]

        {:cont, {:ok, [%{row | type: type} | acc]}}
      else
        _ -> {:halt, {:error, :topic_source_unverified}}
      end
    end)
    |> case do
      {:ok, verified} -> {:ok, Enum.reverse(verified)}
      error -> error
    end
  end

  defp valid_event?(%{type: "tags"} = row, %{type: :subs_post_topic_tags, payload: data}) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(row.tags, [:deterministic]))

    data.tag_digest == Base.encode16(digest, case: :lower) and
      data.revision == row.revision and data.actor_id == row.actor_id and
      data.post_generation == row.post_generation
  end

  defp valid_event?(%{type: type}, %{type: :subs_post_topic_selection})
       when type in ["baseline", "publish"] do
    true
  end

  defp valid_event?(_, _), do: false

  defp covered?(id, fact) do
    Repo.exists?(
      from(f in BindingMatchFact,
        where: f.instance_id == ^id and f.revision == 1 and f.type == "baseline",
        where: not is_nil(f.event_id),
        where:
          f.operation_ref == ^fact.selection_operation_ref and
            f.snapshot_id == ^fact.selection_ref
      )
    )
  end

  defp latest(id) do
    Repo.one(
      from(f in BindingMatchFact,
        where: f.instance_id == ^id,
        order_by: [desc: f.revision],
        limit: 1
      )
    )
  end

  @doc "改名和删除前固定原标签涉及的绑定及其完整标签集合。"
  def affected(%{thread: :post} = tag) do
    if enabled?() or has_history?(tag.id) do
      bindings =
        Repo.all(
          from(b in CMS.Model.ArticleBinding,
            join: a in CMS.Model.ArticleBindingTag,
            on: a.article_binding_id == b.id,
            where: a.tag_id == ^tag.id and b.community_id == ^tag.community_id,
            order_by: b.id
          )
        )

      rows =
        Enum.map(bindings, fn binding ->
          {:ok, instance} = lock(binding)
          {:ok, tags} = CMS.Articles.Bindings.Tags.list(binding)
          {instance, binding, tags}
        end)

      {:ok, rows}
    else
      {:ok, []}
    end
  end

  def affected(_), do: {:ok, []}

  defp has_history?(tag_id) do
    Repo.exists?(
      from(a in CMS.Model.ArticleBindingTag,
        join: i in BindingInstance,
        on: i.physical_binding_id == a.article_binding_id,
        where: a.tag_id == ^tag_id and is_nil(i.closed_at) and not is_nil(i.tag_revision)
      )
    )
  end

  @doc "改名或删除后只登记实际变化，任一失败回滚原命令。"
  def refresh(rows, opts) do
    Enum.reduce_while(rows, {:ok, :recorded}, fn {instance, binding, previous}, result ->
      with {:ok, current} <- CMS.Articles.Bindings.Tags.list(binding),
           {:ok, _} <- record(instance, previous, current, opts) do
        {:cont, result}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "在读旧标签之前锁定当前实例。"
  def lock(binding) do
    if binding.thread == :post do
      active = enabled?()

      case Repo.one(
             from(i in BindingInstance,
               where:
                 i.physical_binding_id == ^binding.id and i.article_id == ^binding.article_id and
                   i.community_id == ^binding.community_id and is_nil(i.closed_at),
               where: ^active or not is_nil(i.tag_revision),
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

  defp enabled? do
    match?({:ok, %{post_topics: true}}, EventHub.live_registry(:post_subscriptions)) or
      (@test_build and Application.get_env(:groupher_server, :isolated_tag_match_facts, false))
  end

  @doc "保存同一操作的前置基线和变更结果。已知缺口不续写。"
  def record(%BindingInstance{} = instance, old_tags, tags, opts) do
    previous = values(old_tags)
    current = values(tags)

    with false <- previous == current,
         {:ok, operation} <- Ecto.UUID.cast(opts[:operation_ref]) do
      record_change(instance, previous, current, operation, opts[:actor_id])
    else
      true -> {:ok, :unchanged}
      :error -> invalidate(instance)
    end
  end

  def record(status, _, _, _) when status in [:disabled, :unverified], do: {:ok, status}

  defp record_change(instance, previous, current, operation, actor_id) do
    latest = latest(instance.id)

    snapshot =
      Repo.one(
        from(p in ArticlePublic,
          where: p.article_id == ^instance.article_id,
          select: p.snapshot_id
        )
      )

    attrs = %{
      instance_id: instance.id,
      actor_id: actor_id,
      operation_ref: operation,
      occurred_at: DateTime.utc_now(:second),
      snapshot_id: snapshot
    }

    case latest do
      nil ->
        if @test_build and Application.get_env(:groupher_server, :isolated_tag_match_facts, false) do
          with {:ok, _} <- insert(attrs, 1, 0, "baseline", previous) do
            insert(attrs, 2, 1, "tags", current)
          end
        else
          {:ok, :unverified}
        end

      %BindingMatchFact{tags: ^previous, snapshot_id: ^snapshot, type: type, revision: revision}
      when type in ["baseline", "tags", "publish"] ->
        changed(instance, attrs, revision + 1, current)

      _ ->
        invalidate(instance)
    end
  end

  defp invalidate(%BindingInstance{tag_revision: nil}), do: {:ok, :unverified}

  defp invalidate(instance) do
    Repo.update_all(from(i in BindingInstance, where: i.id == ^instance.id),
      set: [tag_revision: nil]
    )

    {:ok, :unverified}
  end

  defp changed(instance, attrs, revision, tags) do
    with {:ok, %{post_topics: true} = registry} <- EventHub.live_registry(:post_subscriptions),
         %{module: Subs.TopicEvents, version: 1, listeners: [:controlled_topic_scan]} <-
           registry.events[:subs_post_topic_tags],
         %CMS.Model.PostPublication{} = fact <-
           Repo.get_by(CMS.Model.PostPublication, scope_ref: instance.id),
         true <-
           is_integer(instance.tag_revision) and covered?(instance.id, fact) and
             is_integer(attrs.actor_id),
         {:ok, domains} <- Subs.available_boundaries_in_transaction([instance.community_ref]),
         %{post_generation: generation, boundary: boundary} <- domains[instance.community_ref],
         true <- generation == fact.post_generation,
         {:ok, private} <-
           CMS.Communities.PrivateMembers.boundary_in_transaction(instance.community_id) do
      attrs =
        Map.merge(attrs, %{
          rule_boundary: boundary,
          post_generation: generation,
          private_boundary: private
        })

      with {:ok, row} <- insert(attrs, revision, 1, "tags", tags),
           {:ok, %EventHub.Event{id: id}} <- Subs.topic_tags_changed_in_transaction(fact, row) do
        Repo.update(Ecto.Changeset.change(row, event_id: id))
      else
        {:error, _} = error -> error
        _ -> {:error, :topic_source_unverified}
      end
    else
      {:error, :event_hub_disabled} when is_nil(instance.tag_revision) ->
        insert(attrs, revision, 1, "tags", tags)

      {:error, :event_hub_disabled} ->
        invalidate(instance)

      {:error, _} = error ->
        error

      _ when is_nil(instance.tag_revision) ->
        insert(attrs, revision, 1, "tags", tags)

      _ ->
        invalidate(instance)
    end
  end

  defp values(tags) do
    tags
    |> Enum.sort_by(& &1.id)
    |> Enum.map(&%{"id" => &1.id, "slug" => &1.slug})
  end

  defp insert(attrs, revision, step, type, tags) do
    with {:ok, row} <-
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
           ) do
      advance(row)
    end
  end

  defp advance(%{revision: 1, event_id: nil} = row), do: {:ok, row}

  defp advance(row) do
    query = from(i in BindingInstance, where: i.id == ^row.instance_id and is_nil(i.closed_at))

    query =
      if row.revision == 1 do
        where(query, [i], is_nil(i.tag_revision))
      else
        where(query, [i], i.tag_revision == ^(row.revision - 1))
      end

    case Repo.update_all(query, set: [tag_revision: row.revision]) do
      {1, _} -> {:ok, row}
      {0, _} when is_nil(row.event_id) -> {:ok, row}
      _ -> {:error, :topic_source_unverified}
    end
  end
end
