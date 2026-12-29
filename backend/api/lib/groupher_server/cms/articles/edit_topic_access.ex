defmodule GroupherServer.CMS.Articles.EditTopicAccess do
  @moduledoc """
  编辑和标签变化的话题理由按原操作归并，按独立 Match 复核。订阅资格与提及各自校验，
  交集只在同一原逻辑绑定且当前可读时返回定位。

      编辑选版或标签变化 -> 话题 Match 与提及核验 -> 收件人定位
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo, Subs}
  alias CMS.Model.{ArticleEvent, PostPublication}
  alias CMS.Articles.{EditMention, PostInboxAccess}

  @doc "同一收件人的编辑及标签话题理由批量复核，使用读事务，不获取文章写锁。"
  def proofs(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  def proofs(recipient, rows) do
    read(recipient, rows, anchors(rows), &Subs.verify_post_topic_reads_in_transaction/2)
  end

  @doc "引用首发以 P1 展示，读证仍使用原选择操作与快照。"
  def reference_proofs(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  def reference_proofs(recipient, rows) do
    refs = for %{occurrence: {"publication", ref}} <- rows, do: ref

    publications =
      Repo.all(
        from(f in PostPublication,
          join: event in ArticleEvent,
          on:
            event.operation_ref == f.selection_operation_ref and event.article_id == f.target_ref,
          where: f.occurrence_ref in ^refs and event.type == :publish,
          where: event.after_snapshot_id == f.selection_ref and is_nil(event.before_snapshot_id),
          select: {f.occurrence_ref, {f.selection_ref, event.occurred_at}}
        )
      )
      |> Map.new()

    anchors =
      for row <- rows, {_, ref, generation} <- row.reasons do
        {type, occurrence} = row.occurrence
        {selected, time} = Map.get(publications, occurrence, {occurrence, row.occurred_at})

        %{
          occurrence_type: if(type == "publication", do: :publication, else: :edit),
          occurrence_ref: selected,
          match_ref: ref,
          actor_id: row.actor_id,
          scope_ref: elem(row.scope, 1),
          generation: generation,
          occurred_at: time
        }
      end

    with {:ok, versions} <- CMS.Mentions.SubscriptionInbox.versions(recipient, anchors),
         {:ok, {ids, dependencies, targets}} <-
           read(recipient, rows, anchors, &Subs.verify_reference_reads_in_transaction/2) do
      combined =
        Map.new(rows, fn row ->
          proof =
            Enum.reduce(row.reasons, Map.fetch!(dependencies, row.notice_id), fn {_, ref, _},
                                                                                 acc ->
              Map.merge(acc, Map.fetch!(versions, ref))
            end)

          {row.notice_id, proof}
        end)

      {:ok, {ids, combined, targets}}
    end
  end

  defp read(recipient, rows, anchors, verify) do
    with true <- Repo.in_transaction?(),
         %Accounts.Model.User{} = viewer <- Repo.get(Accounts.Model.User, recipient),
         true <- length(anchors) in 1..500,
         {:ok, evidence} <- read_matches(recipient, anchors, verify),
         scopes = Enum.map(anchors, & &1.scope_ref) |> Enum.uniq(),
         {:ok, dependencies} <- PostInboxAccess.binding_dependencies(scopes),
         {:ok, locations} <- EditMention.locations(:post, viewer, scopes) do
      results(rows, evidence, dependencies, locations)
    else
      _ -> {:error, :unavailable}
    end
  end

  defp anchors(rows) do
    for %{scope: {"binding", scope}, occurrence: {kind, operation}} = row <- rows,
        kind in ["edit", "tag"],
        {type, ref, generation} <- row.reasons,
        type in ["subscription", "subscription_history"] do
      %{
        occurrence_type: if(kind == "tag", do: :tag, else: :edit),
        occurrence_ref: operation,
        match_ref: ref,
        actor_id: row.actor_id,
        scope_ref: scope,
        generation: generation,
        occurred_at: row.occurred_at
      }
    end
  end

  defp read_matches(recipient, anchors, verify) do
    anchors
    |> Enum.chunk_every(100)
    |> Enum.reduce_while({:ok, %{}}, fn batch, {:ok, acc} ->
      case verify.(recipient, batch) do
        {:ok, proofs} -> {:cont, {:ok, Map.merge(acc, proofs)}}
        {:error, _} -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp results(rows, evidence, dependencies, locations) do
    Enum.reduce_while(rows, {:ok, {MapSet.new(), %{}, %{}}}, fn row,
                                                                {:ok, {ids, versions, targets}} ->
      scope = elem(row.scope, 1)
      target = locations[scope]

      with {:ok, version} <- Map.fetch(dependencies, scope),
           {:ok, allowed} <- allowed?(row, evidence, target) do
        versions = Map.put(versions, row.notice_id, version)

        if allowed do
          place = Map.take(target, [:community, :title, :inner_id]) |> Map.put(:thread, :post)

          {:cont,
           {:ok,
            {MapSet.put(ids, row.notice_id), versions, Map.put(targets, row.notice_id, place)}}}
        else
          {:cont, {:ok, {ids, versions, targets}}}
        end
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp allowed?(row, evidence, target) do
    Enum.reduce_while(row.reasons, {:ok, false}, fn {type, ref, generation}, {:ok, allowed} ->
      with %{access: access, eligibility: state} = proof <- evidence[ref],
           {:ok, article} <- target_ref(proof, row, generation),
           true <- type in ["subscription", "subscription_history"] do
        current = type == "subscription" and state == :eligible
        history = row.read and state in [:eligible, :suspended, :terminated]

        visible =
          access == :public and not is_nil(target) and target.article_id == article

        {:cont, {:ok, allowed or (visible and (current or history))}}
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp target_ref(%{match: match}, row, generation) do
    valid_type =
      case row.occurrence do
        {"edit", _} ->
          match.topic_revision > 1

        {"tag", _} ->
          match.topic_evidence["coverage"] == "tag_history"
      end

    if valid_type and match.operation_ref == elem(row.occurrence, 1) and
         match.scope_ref == elem(row.scope, 1) and match.channel_generation == generation do
      {:ok, match.target_ref}
    else
      {:error, :unavailable}
    end
  end

  defp target_ref(%{target_ref: ref, source_scope: scope}, %{scope: {"binding", scope}}, _) do
    {:ok, ref}
  end
end
