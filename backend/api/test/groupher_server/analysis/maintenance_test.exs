defmodule GroupherServer.Test.Analysis.MaintenanceTest do
  @moduledoc false

  use GroupherServer.TestMate, async: false

  import Ecto.Query, only: [from: 2]

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Analysis, CMS}
  alias Analysis.{Config, Maintenance}

  alias Analysis.Model.{
    ArticleDailyMetric,
    ArticleHourlyMetric,
    ArticleHourlySnapshot,
    ArticleParticipant,
    MetricEvent
  }

  alias CMS.Model.ArticleBinding

  setup do
    previous = Application.get_env(:groupher_server, Config, [])

    Application.put_env(
      :groupher_server,
      Config,
      Keyword.merge(previous,
        metric_event_retention_days: 1,
        hourly_metric_retention_months: 1,
        retention_batch_size: 1,
        retention_max_batches: 1,
        retention_snooze_seconds: 1
      )
    )

    on_exit(fn -> Application.put_env(:groupher_server, Config, previous) end)
    :ok
  end

  test "deletes within a row budget and reports remaining work" do
    baseline = Maintenance.metrics()
    {community, article, _attrs, _user} = mock_article(:post)
    binding = Repo.get_by!(GroupherServer.CMS.Model.ArticleBinding, article_id: article.id)
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -100, :day)

    Enum.each(1..2, fn offset ->
      Repo.insert!(%MetricEvent{
        operation_id: Ecto.UUID.generate(),
        community_id: community.id,
        binding_id: binding.id,
        article_type: :post,
        article_id: article.id,
        metric: :upvote_added,
        value: 1,
        actor_type: :all,
        is_authenticated: false,
        policy_version: 1,
        occurred_at: DateTime.add(old, offset, :second),
        aggregated_at: now
      })

      Repo.insert!(%ArticleHourlyMetric{
        community_id: community.id,
        binding_id: binding.id,
        article_type: :post,
        article_id: article.id,
        bucket_started_at: DateTime.add(old, offset, :hour),
        metric: :upvote_added,
        actor_type: :all,
        is_authenticated: false,
        policy_version: 1,
        value: 1
      })
    end)

    Repo.insert!(%MetricEvent{
      operation_id: Ecto.UUID.generate(),
      community_id: community.id,
      binding_id: binding.id,
      article_type: :post,
      article_id: article.id,
      metric: :upvote_added,
      value: 1,
      actor_type: :all,
      is_authenticated: false,
      policy_version: 1,
      occurred_at: old,
      aggregated_at: nil
    })

    assert %{pending: pending, failed: failed} = Maintenance.metrics()
    assert pending == baseline.pending + 1
    assert failed == baseline.failed
    assert %{metric_events: 1, hourly_metrics: 1, more?: true} = Maintenance.delete_expired()
    assert %{metric_events: 1, hourly_metrics: 1, more?: false} = Maintenance.delete_expired()
    assert Repo.aggregate(Ecto.Query.where(MetricEvent, article_id: ^article.id), :count) == 1

    assert Repo.aggregate(Ecto.Query.where(ArticleHourlyMetric, article_id: ^article.id), :count) ==
             0
  end

  @tag :independent_connections
  test "retention reports remaining daily metrics, snapshots and participants when locked" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, _} = mock_article(:post)

      try do
        binding = Repo.get_by!(ArticleBinding, article_id: article.id)
        now = DateTime.utc_now(:second)
        expired = now |> DateTime.add(-2200, :day) |> Helper.Datetime.beginning_of_day()

        retained_snapshot =
          Repo.insert!(%ArticleHourlySnapshot{
            article_id: article.id,
            article_type: :post,
            metric: "upvote",
            bucket_started_at: DateTime.add(expired, 1, :hour),
            pending_count: 0,
            candidate_revision: 2,
            candidate_total: 2,
            interaction_revision: 2,
            total_after: 2
          })

        fixtures = [
          {%ArticleDailyMetric{
             article_id: article.id,
             article_type: :post,
             community_id: community.id,
             binding_id: binding.id,
             bucket_started_at: expired,
             metric: :upvote_added,
             actor_type: :all,
             value: 1
           }, fn -> Analysis.MetricArchive.expired?(now) end},
          {%ArticleHourlySnapshot{
             article_id: article.id,
             article_type: :post,
             metric: "upvote",
             bucket_started_at: expired,
             interaction_revision: 1,
             pending_count: 0,
             candidate_revision: 1,
             candidate_total: 1,
             total_after: 1
           }, fn -> Analysis.HourlySnapshots.expired?(now) end},
          {%ArticleParticipant{article_id: article.id, counted: true, detached_at: expired},
           fn -> Analysis.Participation.expired?(now) end}
        ]

        for {fixture, expired?} <- fixtures do
          row = Repo.insert!(fixture)
          assert_retained_while_locked(row, expired?)
          _ = Maintenance.delete_expired()
          refute Repo.get(fixture.__struct__, row.id)
        end

        assert Repo.get(ArticleHourlySnapshot, retained_snapshot.id)
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp assert_retained_while_locked(%schema{id: id}, expired?) do
    caller = self()

    locker =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact(fn ->
            Repo.one!(from(row in schema, where: row.id == ^id, lock: "FOR UPDATE"))
            send(caller, {:retention_row_locked, self()})

            receive do
              :release -> {:ok, :pass}
            after
              10_000 -> flunk("retention row lock was not released")
            end
          end)
        end)
      end)

    try do
      assert_receive {:retention_row_locked, pid}, 5_000
      assert pid == locker.pid
      assert expired?.()
      assert %{more?: true} = Maintenance.delete_expired()
      assert Repo.get(schema, id)
    after
      send(locker.pid, :release)
      assert {:ok, :pass} = Task.await(locker, 10_000)
    end
  end
end
