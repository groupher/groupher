defmodule GroupherServer.CMS.Interactions.Consumers.Analysis do
  @moduledoc """
  将可靠互动源批量交给 Analysis，原子确认实际已入账范围。

      Analysis Todo -> account / target / claim -> Analysis.record_interactions -> confirmation
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Model.Article
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Outbox.{InteractionProtocol, InteractionQueue, InteractionWork}

  @doc "处理有界动作集合，坏事件只隔离自己的领取。"
  def run do
    with {:ok, claims} <- claim() do
      count = consume(claims)

      with {:ok, _} <- Analysis.repair_interactions() do
        {:ok, count}
      end
    end
  end

  defp claim do
    case InteractionProtocol.registry() do
      {:ok, _} ->
        with {:ok, _} <- InteractionWork.recover(:todo, "analysis", 500),
             {:ok, inputs} <- InteractionWork.claim(:todo, "analysis", 500) do
          {:ok, Enum.map(inputs, & &1.row)}
        end

      {:error, :event_hub_disabled} ->
        with {:ok, _} <- InteractionQueue.recover("analysis") do
          InteractionQueue.claim("analysis")
        end

      {:error, _} = error ->
        error
    end
  end

  defp consume([]), do: 0

  defp consume(claims) do
    result =
      try do
        Repo.transact_result(fn -> record(claims) end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_analysis_sql_failure}
      end

    case result do
      {:ok, count} -> count
      {:error, reason} -> isolate(claims, reason)
    end
  end

  defp isolate([claim], reason) do
    InteractionQueue.fail(claim, reason)
    0
  end

  defp isolate(claims, _reason) do
    {left, right} = Enum.split(claims, div(length(claims), 2))
    consume(left) + consume(right)
  end

  defp record(claims) do
    ids = Enum.map(claims, & &1.event_id)
    initial = Repo.all(from(e in InteractionEvent, where: e.id in ^ids))
    users = initial |> Enum.map(& &1.identity_ref) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    present_users =
      Repo.all(
        from(u in User,
          where: u.id in ^users,
          order_by: u.id,
          select: u.id,
          lock: "FOR KEY SHARE"
        )
      )
      |> MapSet.new()

    article_ids = initial |> Enum.map(& &1.article_ref) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    present_articles =
      Repo.all(
        from(a in Article,
          where: a.id in ^article_ids,
          order_by: a.id,
          select: a.id,
          lock: "FOR KEY SHARE"
        )
      )
      |> MapSet.new()

    with {:ok, current} <- InteractionQueue.lock_batch(claims) do
      events =
        Repo.all(
          from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR SHARE")
        )

      if length(events) != length(claims) do
        Repo.rollback(:interaction_analysis_source_missing)
      end

      {active, deleted} =
        Enum.split_with(events, &MapSet.member?(present_articles, &1.article_ref))

      active =
        Enum.map(active, fn event ->
          if MapSet.member?(present_users, event.identity_ref) do
            event
          else
            %{event | identity_ref: nil}
          end
        end)

      removed = MapSet.new(deleted, & &1.id)
      {terminated, valid} = Enum.split_with(current, &MapSet.member?(removed, &1.event_id))

      with {:ok, _} <- Analysis.record_interactions(active),
           {:ok, confirmed} <- InteractionWork.complete_locked(current, valid, terminated) do
        {:ok, confirmed}
      end
    end
  end
end
