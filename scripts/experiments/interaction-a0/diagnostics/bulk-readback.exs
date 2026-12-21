defmodule InteractionA0.Diagnostics.BulkReadback do
  @moduledoc """
  仅替换输入窗口外的逐人夹具核验，按1000个账号/命令独立读回。
  不改变身份、Fact、Receipt、请求或计时窗口中的任何数据库操作。
  """
  import Ecto.Query
  import ExUnit.Assertions
  alias GroupherServer.Repo
  alias GroupherServer.CMS.Model.{ArticleUpvote, PostReactionInfo, CommandReceipt}
  alias GroupherServer.Analysis.Model.ArticleParticipant
  alias GroupherServer.Observer.Logs.Model.Event
  @key {__MODULE__, :snapshot}

  def verify_initial!(fixtures) do
    data = snapshot(fixtures)

    for f <- fixtures do
      assert state(data, f) == f.initial
      assert receipt(data, f) == f.initial_receipt
    end

    {:ok, :verified}
  end

  def cache_final!(fixtures) do
    Process.put(@key, snapshot(fixtures))
    {:ok, :cached}
  end

  def clear, do: Process.delete(@key)
  def state(f), do: state(Process.get(@key) || raise("bulk snapshot missing"), f)
  def receipt(f), do: receipt(Process.get(@key) || raise("bulk snapshot missing"), f)

  def events(f),
    do: Map.get((Process.get(@key) || raise("bulk snapshot missing")).events, event_key(f), [])

  defp state(data, f) do
    %{
      participant: MapSet.member?(data.participants, {f.article_id, f.user.id}),
      projection: MapSet.member?(data.projections, f.article_id),
      voted: MapSet.member?(data.facts, {f.article_id, f.user.id})
    }
  end

  defp receipt(data, f) do
    Map.get(data.receipts, {to_string(f.user.id), f.command_id})
  end

  defp event_key(f), do: {f.community_id, to_string(f.user.id), f.command_id}

  defp snapshot(fixtures) do
    users = Enum.map(fixtures, & &1.user.id)
    commands = Enum.map(fixtures, & &1.command_id)
    targets = Enum.map(fixtures, & &1.article_id) |> Enum.uniq()

    participants =
      chunks(users, fn ids ->
        Repo.all(
          from(p in ArticleParticipant,
            where: p.user_id in ^ids,
            select: {p.article_id, p.user_id}
          )
        )
      end)
      |> MapSet.new()

    facts =
      chunks(users, fn ids ->
        Repo.all(
          from(f in ArticleUpvote,
            where: f.user_id in ^ids,
            select: {f.article_id, f.user_id}
          )
        )
      end)
      |> MapSet.new()

    expected = MapSet.new(fixtures, &{&1.article_id, &1.user.id})
    assert MapSet.subset?(facts, expected), "unexpected Fact target for an owned actor"

    projections =
      chunks(targets, fn ids ->
        Repo.all(from(p in PostReactionInfo, where: p.article_id in ^ids, select: p.article_id))
      end)
      |> MapSet.new()

    receipts =
      chunks(commands, fn ids ->
        Repo.all(
          from(r in CommandReceipt, where: r.command_id in ^ids and r.initiator_type == "user")
        )
      end)
      |> Map.new(fn r ->
        outcome =
          case r.confirmation do
            %{"data" => %{"outcome" => value}} when is_binary(value) -> String.upcase(value)
            _ -> nil
          end

        {{r.initiator_key, r.command_id},
         %{
           initiator_type: r.initiator_type,
           initiator_key: r.initiator_key,
           operation_ref: r.operation_ref,
           outcome: outcome
         }}
      end)

    events =
      chunks(commands, fn ids ->
        Repo.all(
          from(e in Event,
            where: e.command_id in ^ids and e.initiator_type == "user",
            select:
              {e.community_id, e.initiator_key, e.command_id,
               %{
                 http_request_id: e.http_request_id,
                 event: e.event,
                 operation_ref: e.operation_ref,
                 outcome: e.outcome
               }}
          )
        )
      end)
      |> Enum.group_by(fn {c, u, cmd, _} -> {c, u, cmd} end, &elem(&1, 3))

    %{
      participants: participants,
      facts: facts,
      projections: projections,
      receipts: receipts,
      events: events
    }
  end

  defp chunks(values, run), do: values |> Enum.chunk_every(1000) |> Enum.flat_map(run)
end
