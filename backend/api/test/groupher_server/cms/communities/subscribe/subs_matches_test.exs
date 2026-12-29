Code.require_file("../../../../support/subs_match_registry.exs", __DIR__)

defmodule GroupherServer.Test.Subs.MatchesTest do
  @moduledoc "真实 Post 和条件进入隔离 Match 入口；P1 及其来源事件由夹具表示。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{EventHub, Performance, Subs}
  alias CMS.Articles.BindingInstances
  alias CMS.Model.{ArticleBinding, ArticleEvent, ArticlePublic, CommandReceipt}
  alias EventHub.Model.{Event, WorkItem}
  alias Performance.SqlCapture
  alias Subs.Persist.Matches
  alias Subs.Model.Match
  alias Test.Subs.MatchRegistry

  setup do
    key = :subs_community_commands
    original = Application.get_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      if is_nil(original) do
        Application.delete_env(:groupher_server, key)
      else
        Application.put_env(:groupher_server, key, original)
      end
    end)

    {:ok, author} = db_insert(:user)
    {:ok, first} = db_insert(:user)
    {:ok, second} = db_insert(:user)
    {:ok, site} = mock_community(author)

    %{site: site, author: author, first: choose(site, first), second: choose(site, second)}
  end

  test "每个真实 Post 与条件独立；同一原发生重试零增量", f do
    first = origin(f, f.first)
    # 同一 CMS 父操作下另一目标的独立 P1；命令实际只发布一个目标。
    another = %{origin(f, f.first) | operation_ref: first.operation_ref}

    another_reader = %{
      first
      | condition_id: f.second.condition_id,
        recipient_id: f.second.recipient_id
    }

    registry = MatchRegistry.registry!()

    {first_result, fresh} =
      SqlCapture.capture("fresh", "subs_match", fn -> claim(first, registry) end)

    assert {:ok, saved} = first_result

    {replay_result, replay} =
      SqlCapture.capture("replay", "subs_match", fn -> claim(first, registry) end)

    assert {:ok, ^saved} = replay_result
    # 首次插入后按原 Match 锁定并复核邮件渠道，重放只读已保存的 Match。
    assert SqlCapture.counts(fresh.queries)["sql-count"] == 6
    assert SqlCapture.counts(replay.queries)["sql-count"] == 4

    assert statements(fresh) == [
             {"SELECT", "rule_domains"},
             {"SELECT", "rule_domains"},
             {"INSERT", "matches"},
             {"SELECT", "matches"},
             {"INSERT", "event_hub_events"},
             {"SELECT", "event_hub_retirements"}
           ]

    assert statements(replay) == [
             {"SELECT", "rule_domains"},
             {"SELECT", "rule_domains"},
             {"INSERT", "matches"},
             {"SELECT", "matches"}
           ]

    if System.get_env("SUBS_MATCH_SQL") == "1" do
      for {name, sample} <- [{:fresh, fresh}, {:replay, replay}] do
        IO.inspect(
          {name, SqlCapture.counts(sample.queries), sample.elapsedUs,
           Enum.map(sample.queries, &{&1.verb, &1.source})}
        )
      end
    end

    assert {:ok, second_target} = claim(another, registry)
    assert {:ok, second_condition} = claim(another_reader, registry)
    refs = Enum.map([saved, second_target, second_condition], & &1.match_ref)
    assert length(Enum.uniq(refs)) == 3

    for match <- [saved, second_target, second_condition] do
      event = event_for(match)
      assert event.operation_ref == match.operation_ref
      assert event.causation_id == match.source_event_id
      assert event.occurred_at == match.occurred_at
      assert event.dispatch_status == :pending

      assert event.payload == %{
               "match_ref" => match.match_ref,
               "recipient_id" => match.recipient_id,
               "target_ref" => match.target_ref,
               "scope_ref" => match.scope_ref,
               "occurrence_ref" => match.occurrence_ref
             }

      assert {:ok, receipt} = EventHub.handoff(registry, event.id, %{})
      assert {:ok, ^receipt} = EventHub.handoff(registry, event.id, %{})

      assert %WorkItem{status: :pending, item_key: "main"} =
               Repo.get_by!(WorkItem, event_id: event.id, listener_key: "isolated_subs_inbox")
    end
  end

  test "唯一键撞上不同的原目标、选版或操作时保留首次依据", f do
    origin = origin(f, f.first)
    assert {:ok, saved} = claim(origin)
    event = event_for(saved)

    for field <- [:target_ref, :selection_ref, :operation_ref, :source_event_id] do
      assert {:error, :match_conflict} = claim(Map.put(origin, field, Ecto.UUID.generate()))
    end

    assert Repo.get!(Match, saved.match_ref) == saved
    assert event_for(saved) == event
  end

  test "交接失效及交接登记后的外层故障均回滚，可重新领取", f do
    origin = origin(f, f.first)
    assert {:error, :unknown_event} = claim(origin, EventHub.registry!())
    refute Repo.get_by(Match, occurrence_ref: origin.occurrence_ref)

    assert {:error, {:abort, ref}} =
             EventHub.transact(fn ->
               assert {:ok, record} =
                        Matches.claim_in_transaction(MatchRegistry.registry!(), origin)

               assert event_for(record)
               {:error, {:abort, record.match_ref}}
             end)

    refute Repo.get(Match, ref)
    refute Repo.get_by(Event, type: "subs_match_created", suboperation_ref: ref)
    assert {:ok, record} = claim(origin)
    assert event_for(record)
  end

  test "晚选、缺域、不匹配代次与暂停后的恢复均不补发", f do
    origin = origin(f, f.first)
    assert {:error, :rule_domain_unverified} = claim(%{origin | community_ref: "unverified"})

    assert {:error, :match_ineligible} =
             claim(%{origin | post_generation: origin.post_generation + 1})

    assert {:error, :match_ineligible} = claim(%{origin | rule_boundary: 0})

    actor = f.first.actor

    request = %{
      subscription_id: f.first.subscription_id,
      revision: f.first.revision,
      action: :pause
    }

    assert {:ok, %{current: paused}} =
             Subs.update_community(f.site, actor, Ecto.UUID.generate(), request)

    assert {:error, :match_ineligible} = claim(origin)

    request = %{request | revision: paused.revision, action: :resume}
    assert {:ok, _} = Subs.update_community(f.site, actor, Ecto.UUID.generate(), request)
    assert {:error, :match_ineligible} = claim(origin)
    refute Repo.get_by(Match, occurrence_ref: origin.occurrence_ref)
  end

  defp statements(sample) do
    for query <- sample.queries, query.verb in ["SELECT", "INSERT"] do
      {query.verb, query.source}
    end
  end

  defp choose(site, actor) do
    request = %{action: :select, subscription_id: 0, revision: 0}

    assert {:ok, %{current: current}} =
             Subs.update_community(site, actor, Ecto.UUID.generate(), request)

    Map.merge(current, %{actor: actor, recipient_id: actor.id})
  end

  defp origin(f, reader) do
    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.author}})

    assert {:ok, post} =
             create_published_article(f.site, :post, attrs, f.author, command_id: command)

    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    event = Repo.get_by!(ArticleEvent, operation_ref: receipt.operation_ref, type: :publish)
    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: f.site.id)

    assert {:ok, [instance]} =
             Repo.transact_result(fn ->
               BindingInstances.resolve_active_scopes_in_transaction([binding])
             end)

    assert {:ok, current} = Subs.Query.current(f.site.ref, reader.recipient_id)

    %Match{
      authorization_type: :public_post,
      community_ref: f.site.ref,
      recipient_id: reader.recipient_id,
      condition_id: reader.condition_id,
      target_ref: post.id,
      scope_ref: instance.id,
      selection_ref: Repo.get!(ArticlePublic, post.id).snapshot_id,
      occurrence_ref: Ecto.UUID.generate(),
      source_event_id: Ecto.UUID.generate(),
      operation_ref: receipt.operation_ref,
      occurred_at: event.inserted_at,
      rule_boundary: current.boundary,
      post_generation: current.post_generation
    }
  end

  defp claim(origin, registry \\ MatchRegistry.registry!()) do
    EventHub.transact(fn -> Matches.claim_in_transaction(registry, origin) end)
  end

  defp event_for(match) do
    Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: match.match_ref)
  end
end
