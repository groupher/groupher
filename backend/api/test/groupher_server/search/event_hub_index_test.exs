defmodule GroupherServer.Search.EventHubIndexTest do
  @moduledoc "隔离装配真实 EventHub，验收索引领取、积压及终局后的拒旧。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Performance, Repo, Search}

  alias CMS.Model.{
    ArticleEvent,
    ArticleLifecycle,
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    CommandReceipt
  }

  alias CMS.SearchArtiments.{RevisionProjection, Revisions}
  alias EventHub.{Meta, Model, Registry, Runner, WorkItems}
  alias Performance.SqlCapture
  alias Search.Model.Document

  @listener :isolated_search_revision
  @revisions [:article_revision, :binding_revision, :resource_revision]

  defmodule Facts do
    use GroupherServer.EventHub

    @identity [:article_id, :scope_ref]
    @revisions [:article_revision, :binding_revision, :resource_revision]
    event(:isolated_search_revision_ready,
      required: @identity ++ @revisions ++ [:phase],
      identity: @identity ++ @revisions,
      compare: [:phase],
      validator: :valid_revision_payload?
    )

    def valid_revision_payload?(payload) do
      match?({:ok, _}, Ecto.UUID.cast(payload.article_id)) and
        payload.phase in ["current", "closed"] and
        Enum.all?([:scope_ref | @revisions], fn field ->
          is_integer(payload[field]) and payload[field] > 0
        end)
    end
  end

  defmodule Receiver do
    use GroupherServer.EventHub, key: :isolated_search_revision
    listen([:isolated_search_revision_ready])

    @impl true
    def handle(%{payload: payload}, _) do
      key = {:article, :post, payload.article_id, payload.scope_ref}
      phase = if payload.phase == "current", do: :current, else: :closed
      expected = Map.take(payload, [:article_revision, :binding_revision, :resource_revision])

      case RevisionProjection.receive_in_transaction(key, phase, expected) do
        {:ok, _} -> {:ok, :completed}
        {:error, :index_unavailable} -> {:error, {:retry, :index_unavailable}}
        {:error, reason} when is_atom(reason) -> {:error, {:failed, reason}}
        {:error, _} -> {:error, {:failed, :invalid_source}}
      end
    end
  end

  setup do
    registry =
      Registry.assemble!([Facts, Receiver], [{@listener, :runner}], [], [], %{
        build: "isolated-search",
        instance: "test"
      })

    {site, article, _, owner} = mock_article(:post)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)
    %{registry: registry, site: site, article: article, owner: owner, binding: binding}
  end

  test "停消费时持久积压，恢复后读取最新选版并确认全部来源", fixture do
    {first, _} = publish_created(fixture)
    assert {:ok, [%{status: :completed, event_id: ^first}]} = consume(fixture, 1)
    original = document(fixture)

    second = republish(fixture, "中间选版")
    third = republish(fixture, "最终选版")
    assert statuses([second, third]) == %{second => :pending, third => :pending}
    assert document(fixture) == original

    previous = System.get_env("SCENARIO_SQL_ATTRIBUTION")
    System.put_env("SCENARIO_SQL_ATTRIBUTION", "1")

    {result, capture} =
      try do
        SqlCapture.capture(fixture.article.id, "EventHub 恢复领取", fn ->
          assert {:ok, claims} = WorkItems.claim_batch(Atom.to_string(@listener), 0, 2)
          assert %{^second => old, ^third => latest} = Map.new(claims, &{&1.event_id, &1})
          Runner.run(fixture.registry, @listener, [old, latest])
        end)
      after
        case previous do
          nil -> System.delete_env("SCENARIO_SQL_ATTRIBUTION")
          value -> System.put_env("SCENARIO_SQL_ATTRIBUTION", value)
        end
      end

    assert {:ok,
            [
              %{event_id: ^second, status: :completed, claim_generation: 1},
              %{event_id: ^third, status: :completed, claim_generation: 1}
            ]} = result

    assert %{state: :active, title: "最终选版", article_revision: 3} = document(fixture)
    assert {:ok, []} = consume(fixture, 2)

    [claim_sql, old_sql, latest_sql] =
      capture.queries
      |> Enum.chunk_by(&(&1.verb in ["BEGIN", "COMMIT"]))
      |> Enum.reject(fn [query | _] -> query.verb in ["BEGIN", "COMMIT"] end)

    refute Enum.any?(claim_sql ++ old_sql, &(&1.source in ["index_state", "documents"]))
    assert Enum.any?(old_sql, &(&1.normalizedSql =~ "pg_try_advisory_xact_lock_shared"))
    assert [index_lock] = Enum.filter(latest_sql, &(&1.source == "index_state"))
    assert index_lock.normalizedSql =~ "FOR SHARE SKIP LOCKED"

    assert [article_lock, binding_lock] =
             Enum.filter(latest_sql, &(&1.normalizedSql =~ "advisory_xact_lock_shared"))

    assert article_lock.normalizedSql =~ "pg_try_advisory_xact_lock_shared"
    assert binding_lock.normalizedSql =~ "pg_advisory_xact_lock_shared"
    assert article_lock.sequence < binding_lock.sequence
    assert binding_lock.sequence < index_lock.sequence

    assert [insert, replace] =
             Enum.filter(latest_sql, &(&1.source == "documents" and &1.verb == "INSERT"))

    assert insert.normalizedSql =~ "DO NOTHING"
    assert replace.normalizedSql =~ "DO UPDATE"
    assert index_lock.sequence < insert.sequence
    assert insert.sequence < replace.sequence

    report_sql(capture, "两条积压恢复")
  end

  test "已领取的旧公开任务晚于删除完成，拒绝写入且不复活", fixture do
    {first, old_row} = publish_created(fixture)

    assert {:ok, [%{event_id: ^first, status: :claimed} = old_claim]} =
             WorkItems.claim_batch(Atom.to_string(@listener), 0, 1)

    deleted = destroy(fixture)
    assert statuses([first, deleted]) == %{first => :claimed, deleted => :pending}
    assert {:ok, [%{event_id: ^deleted, status: :completed}]} = consume(fixture, 1)

    terminal = document(fixture)

    assert %{state: :deleted, article_revision: 2, binding_revision: 2, plain_text: nil} =
             terminal

    assert {{:ok, [%{event_id: ^first, status: :completed}]}, capture} =
             SqlCapture.capture(fixture.article.id, "EventHub 旧领取", fn ->
               Runner.run(fixture.registry, @listener, [old_claim])
             end)

    refute Enum.any?(capture.queries, &(&1.source in ["index_state", "documents"]))
    assert {:error, reason} = Search.persist_documents([old_row])
    assert reason in [:terminal_deleted, :stale_revision]
    assert document(fixture) == terminal
    assert {:error, :stale_claim} = Runner.run(fixture.registry, @listener, [old_claim])
    assert {:ok, []} = consume(fixture, 2)
    report_sql(capture, "终局后的旧领取")
  end

  defp publish_created(fixture) do
    %{article: article, binding: binding} = fixture
    event = Repo.get_by!(ArticleEvent, article_id: article.id, type: :create)

    publish(fixture, fn ->
      record(fixture, event.operation_ref, [
        source(article, :create),
        scope(article, binding, :open)
      ])
    end)
  end

  defp republish(fixture, title) do
    %{site: site, article: article, owner: owner} = fixture
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    public = Repo.get!(ArticlePublic, article.id)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               copy.id,
               %{title: title},
               copy.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, owner,
               minutes: -60
             )

    {id, _} =
      publish(fixture, fn ->
        command = Ecto.UUID.generate()

        assert {:ok, _} =
                 CMS.Articles.publish_article(
                   article,
                   site,
                   %{working_copy_id: saved.id, revision: saved.revision},
                   public.snapshot_id,
                   owner,
                   command
                 )

        operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
        record(fixture, operation, [source(article, :publish)])
      end)

    id
  end

  defp destroy(fixture) do
    %{site: site, article: article, binding: binding} = fixture

    {id, _} =
      publish(fixture, fn ->
        operation = Ecto.UUID.generate()
        lifecycle = Repo.get_by!(ArticleLifecycle, article_id: article.id)
        assert {:ok, _} = CMS.Articles.Lifecycle.transition(article, :destroy, lifecycle.version)

        assert {:ok, :retained} =
                 CMS.Articles.RetainedHistory.remove_workspace(article, site.id, operation)

        record(
          fixture,
          operation,
          [scope(article, binding, :close), source(article, :destroy)],
          :closed
        )
      end)

    id
  end

  defp publish(fixture, callback) do
    assert {:ok, {id, row}} = EventHub.transact(callback)

    assert {:ok, %{"listeners" => %{"isolated_search_revision" => %{"items" => [_]}}} = receipt} =
             EventHub.handoff(fixture.registry, id, %{})

    assert {:ok, ^receipt} = EventHub.handoff(fixture.registry, id, %{})
    {id, row}
  end

  defp record(fixture, operation, changes, phase \\ :current) do
    assert {:ok, _} = Revisions.record_in_transaction(operation, changes)
    key = {:article, :post, fixture.article.id, fixture.binding.id}

    result =
      case phase do
        :current -> RevisionProjection.current_in_transaction([key])
        :closed -> RevisionProjection.closed_in_transaction([key])
      end

    assert {:ok, [row]} = result

    payload =
      row
      |> Map.take([:article_id, :scope_ref | @revisions])
      |> Map.put(:phase, Atom.to_string(phase))

    meta = %Meta{operation_ref: operation, occurred_at: DateTime.utc_now(:second)}

    assert {:ok, event} =
             EventHub.persist(fixture.registry, :isolated_search_revision_ready, 1, payload, meta)

    assert {:ok, duplicate} =
             EventHub.persist(fixture.registry, :isolated_search_revision_ready, 1, payload, meta)

    assert duplicate.id == event.id
    {:ok, {event.id, row}}
  end

  defp source(article, action) do
    %{target_type: :article, article_id: article.id, thread: :post, action: action}
  end

  defp scope(article, binding, action) do
    %{
      target_type: :binding,
      article_id: article.id,
      thread: :post,
      action: action,
      scope_ref: binding.id
    }
  end

  defp statuses(ids) do
    Repo.all(from(w in Model.WorkItem, where: w.event_id in ^ids, select: {w.event_id, w.status}))
    |> Map.new()
  end

  defp consume(fixture, limit), do: EventHub.consume(fixture.registry, @listener, 0, limit)

  defp document(fixture) do
    Repo.get_by!(Document, scope_ref: fixture.binding.id, type: :article)
  end

  defp report_sql(capture, label) do
    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: label)
  end
end
