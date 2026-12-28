defmodule GroupherServer.CMS.Articles.EditTopicAccess do
  @moduledoc """
  编辑话题理由按原操作归并，按独立 Match 复核。订阅资格与提及各自校验，
  交集只在同一原逻辑绑定且当前可读时返回定位。

      编辑选版 -> 话题 Match 与提及核验 -> 收件人定位
  """

  alias GroupherServer.{Accounts, CMS, Repo, Subs}
  alias CMS.Articles.{EditMention, PostInboxAccess}

  @doc "同一收件人的编辑话题理由批量复核，使用读事务，不获取文章写锁。"
  def proofs(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  def proofs(recipient, rows) do
    with true <- Repo.in_transaction?(),
         %Accounts.Model.User{} = viewer <- Repo.get(Accounts.Model.User, recipient),
         anchors = anchors(rows),
         true <- length(anchors) in 1..500,
         {:ok, evidence} <- read_matches(recipient, anchors),
         scopes = Enum.map(anchors, & &1.scope_ref) |> Enum.uniq(),
         {:ok, dependencies} <- PostInboxAccess.binding_dependencies(scopes),
         {:ok, locations} <- EditMention.locations(:post, viewer, scopes) do
      results(rows, evidence, dependencies, locations)
    else
      _ -> {:error, :unavailable}
    end
  end

  defp anchors(rows) do
    for %{scope: {"binding", scope}, occurrence: {"edit", operation}} = row <- rows,
        {type, ref, generation} <- row.reasons,
        type in ["subscription", "subscription_history"] do
      %{
        occurrence_type: :edit,
        occurrence_ref: operation,
        match_ref: ref,
        actor_id: row.actor_id,
        scope_ref: scope,
        generation: generation,
        occurred_at: row.occurred_at
      }
    end
  end

  defp read_matches(recipient, anchors) do
    anchors
    |> Enum.chunk_every(100)
    |> Enum.reduce_while({:ok, %{}}, fn batch, {:ok, acc} ->
      case Subs.verify_post_topic_reads_in_transaction(recipient, batch) do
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
      with %{match: match, access: access, eligibility: state} <- evidence[ref],
           true <- match.topic_revision > 1 and match.operation_ref == elem(row.occurrence, 1),
           true <-
             match.scope_ref == elem(row.scope, 1) and match.channel_generation == generation,
           true <- type in ["subscription", "subscription_history"] do
        current = type == "subscription" and state == :eligible
        history = row.read and state in [:eligible, :suspended, :terminated]

        visible =
          access == :public and not is_nil(target) and target.article_id == match.target_ref

        {:cont, {:ok, allowed or (visible and (current or history))}}
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end
end
