# 在热点压测结束后，用同一隔离测试库核对 Analysis 消费结果。
# MIX_ENV=test TEST_DB_NAME=... TICKET_FEEDBACK_PERF_OUTPUT=... \
#   mix run --no-start scripts/ticket_hourly_snapshot_audit.exs
import Ecto.Query

alias GroupherServer.{Analysis, Repo}
alias Analysis.Model.{ArticleHourlyMetric, ArticleHourlySnapshot, MetricEvent}

database = System.fetch_env!("TEST_DB_NAME")
output = System.fetch_env!("TICKET_FEEDBACK_PERF_OUTPUT")
config = Repo.config()

unless Mix.env() == :test and config[:database] == database and
         String.ends_with?(database, "_test") and config[:hostname] in ["localhost", "127.0.0.1"] do
  raise "必须选择本地隔离测试库"
end

%{"database" => ^database} = Jason.decode!(File.read!(Path.join(output, "fixture.json")))
windows = Jason.decode!(File.read!(Path.join(output, "capacity-controlled.json")))["windows"]

posts =
  for window <- windows,
      post <- window["reactions"],
      into: %{},
      do: {post["post_id"], post["votes"]}

ids = Map.keys(posts)

Application.put_env(
  :groupher_server,
  Repo,
  Keyword.merge(config, pool: DBConnection.ConnectionPool, log: false)
)

{:ok, _} = Application.ensure_all_started(:groupher_server)
Logger.configure(level: :warning)

events = from(e in MetricEvent, where: e.article_id in ^ids)
pending = from(e in events, where: is_nil(e.aggregated_at))
before_count = Repo.aggregate(pending, :count)

{us, _total} =
  :timer.tc(fn ->
    Stream.repeatedly(&Analysis.aggregator_drain/0)
    |> Enum.reduce_while(0, fn
      {:ok, count, false}, total -> {:halt, total + count}
      {:ok, count, true}, total -> {:cont, total + count}
      {:error, reason}, _total -> raise "Analysis 聚合失败：#{inspect(reason)}"
    end)
  end)

0 = Repo.aggregate(pending, :count)
hour = fn dt -> DateTime.from_unix!(div(DateTime.to_unix(dt), 3600) * 3600) end

facts = Repo.all(events)

for window <- windows do
  ids = Enum.map(window["reactions"], & &1["post_id"])
  sample_file = "#{window["scenario"]["name"]}-#{window["mode"]}-samples.json"
  samples = Jason.decode!(File.read!(Path.join(output, sample_file)))

  expected_counts = %{
    # seed_votes 为每篇帖子用真实命令建立一个赞，剩下的旧点赞夹具批量插入。
    upvote_added:
      length(ids) + Enum.count(samples, &(&1["type"] == "upvote" and &1["reaction_changed"])),
    upvote_removed: Enum.count(samples, &(&1["type"] == "undo" and &1["reaction_changed"])),
    comment_created: Enum.count(samples, &(&1["type"] == "comment" and &1["status"] == "ok"))
  }

  actual_counts =
    facts
    |> Enum.filter(&(&1.article_id in ids))
    |> Enum.frequencies_by(& &1.metric)

  for {metric, count} <- expected_counts do
    unless Map.get(actual_counts, metric, 0) == count do
      raise "原始事件数与成功的 #{metric} 命令和初始化操作不符"
    end
  end
end

counts =
  facts
  |> Enum.group_by(&{&1.article_id, hour.(&1.occurred_at), &1.metric}, & &1.value)
  |> Map.new(fn {key, values} -> {key, Enum.sum(values)} end)

actual_counts =
  Repo.all(from(h in ArticleHourlyMetric, where: h.article_id in ^ids))
  |> Enum.group_by(&{&1.article_id, &1.bucket_started_at, &1.metric}, & &1.value)
  |> Map.new(fn {key, values} -> {key, Enum.sum(values)} end)

unless counts == actual_counts, do: raise("小时次数与来源事件不符")

upvotes = Enum.filter(facts, &(&1.metric in [:upvote_added, :upvote_removed]))

expected =
  upvotes
  |> Enum.group_by(&{&1.article_id, hour.(&1.occurred_at)})
  |> Map.new(fn {key, rows} ->
    latest = Enum.max_by(rows, & &1.interaction_revision)
    {key, {latest.interaction_revision, latest.total_after}}
  end)

stored =
  Repo.all(from(s in ArticleHourlySnapshot, where: s.article_id in ^ids and s.metric == "upvote"))
  |> Map.new(fn s ->
    {{s.article_id, s.bucket_started_at}, {s.interaction_revision, s.total_after}}
  end)

unless expected == stored, do: raise("小时末赞数或版本与最高版本事件不符")

for {id, votes} <- posts do
  {_version, value} =
    stored
    |> Enum.filter(fn {{article_id, _}, _} -> article_id == id end)
    |> Enum.map(&elem(&1, 1))
    |> Enum.max()

  unless value == votes, do: raise("最终快照与实际点赞记录数不符")
end

report = %{
  pending_before: before_count,
  pending_after: 0,
  drain_ms: us / 1000,
  events: length(facts),
  upvote_events: length(upvotes),
  checked_hours: map_size(stored),
  hourly_totals:
    Enum.reduce(facts, %{}, fn event, totals ->
      Map.update(totals, event.metric, event.value, &(&1 + event.value))
    end),
  final_vote_counts: posts,
  consistent: true
}

File.write!(Path.join(output, "analysis-audit.json"), Jason.encode!(report, pretty: true))
