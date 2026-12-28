defmodule GroupherServer.Test.Subs.PostResourceMatch do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Activity, CMS, EventHub, Messaging, Passport, Repo, Subs}
  alias Activity.Model.PostLog
  alias CMS.Articles.PostPublicationJoint
  alias CMS.Comments.NoticeFact
  alias CMS.Model.{CommandReceipt, PostPublication}
  alias EventHub.Model.{Event, WorkItem}
  alias EventHub.{Runner, WorkItems}
  alias Messaging.NotificationRead
  alias Subs.Commands.UpdatePost
  alias Subs.Model.Match

  setup do
    for key <- [
          :subs_community_commands,
          :post_publication_joint,
          :post_comment_joint,
          :post_resource_joint,
          :direct_preferences
        ] do
      old = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {:ok, author} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, actor} = db_insert(:user)

    for user <- [author, reader] do
      assert {:ok, _} =
               Messaging.update_direct_preferences(user, Ecto.UUID.generate(), %{
                 enabled: true,
                 generation: 0
               })
    end

    {:ok, site} = mock_community(author)
    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: author}})

    assert {:ok, post} =
             create_published_article(site, :post, attrs, author,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    %{site: site, author: author, reader: reader, actor: actor, post: post, fact: fact}
  end

  for order <- [:direct_first, :match_first] do
    test "原评论首次可见后，#{order} 只确认一次，退订保留直接依据", f do
      selected = choose(f, f.author)
      {comment, source} = create(f, mock_comment("original"))

      direct =
        Repo.get_by!(Event, type: "post_comment_noticed", operation_ref: source.operation_ref)

      if unquote(order) == :direct_first do
        consume(direct, NoticeFact.registry!(), :post_comment_notice)
        assert reasons(comment, f.author) == ["comment"]
      end

      consume(source, Subs.ResourceEvents.registry!(), :isolated_subs_resource)
      match = Repo.get_by!(Match, source_event_id: source.id, recipient_id: f.author.id)
      assert match.condition_option_type == :post_comment
      assert match.resource_occurrence == Integer.to_string(comment.id)
      assert match.occurrence_ref == source.causation_id
      event = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: source.id)
      consume(event, Subs.ResourceEvents.registry!(), :isolated_subs_resource)

      if unquote(order) == :match_first do
        consume(direct, NoticeFact.registry!(), :post_comment_notice)
      end

      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(f.author.id)
      assert reasons(comment, f.author) == ["comment", "subscription"]
      revoke(f, f.author, selected)
      assert reasons(comment, f.author) == ["comment"]
      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(f.author.id)
    end
  end

  test "原评论页只命中连续资格，迟到重放及撤权不增加新提醒", f do
    selected = choose(f, f.reader)
    {comment, source} = create(f, mock_comment("first"))
    choose(f, f.actor)
    consume(source, Subs.ResourceEvents.registry!(), :isolated_subs_resource)
    match = Repo.get_by!(Match, source_event_id: source.id)
    assert match.recipient_id == f.reader.id
    event = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: source.id)
    consume(event, Subs.ResourceEvents.registry!(), :isolated_subs_resource)
    assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(f.reader.id)
    assert reasons(comment, f.reader) == ["subscription"]

    assert {:ok, %{entries: [%{id: display, read_ref: reference}]}} =
             Messaging.inbox_page(f.reader.id, :notification, 10, nil)

    anchor = %{
      match_ref: match.match_ref,
      scope_ref: match.scope_ref,
      occurrence_ref: Integer.to_string(comment.id),
      actor_id: f.actor.id,
      occurred_at: match.occurred_at,
      generation: match.channel_generation
    }

    verify = fn recipient, anchors ->
      Repo.transact_result(fn ->
        Subs.verify_post_comment_reads_in_transaction(recipient, anchors)
      end)
    end

    assert {:ok, proofs} = verify.(f.reader.id, [anchor])
    assert %{access: :public, eligibility: :eligible, match: ^match} = proofs[match.match_ref]
    utc_anchor = %{anchor | occurred_at: %{anchor.occurred_at | time_zone: "UTC"}}
    assert {:ok, ^proofs} = verify.(f.reader.id, [utc_anchor])
    assert {:error, :resource_unverified} = verify.(f.actor.id, [anchor])

    assert {:error, :resource_unverified} =
             verify.(f.reader.id, [%{anchor | actor_id: f.author.id}])

    lifecycle = Repo.get_by!(CMS.Model.CommentLifecycle, comment_id: comment.id)

    assert {:ok, block} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                 operation_ref: Ecto.UUID.generate(),
                 scope_key: "platform",
                 type: :manual_hold,
                 source_ref: "resource-proof",
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    assert Repo.reload!(lifecycle).state == :visible
    assert {:ok, held} = verify.(f.reader.id, [anchor])
    assert %{access: :unavailable, eligibility: :eligible} = held[match.match_ref]
    assert {:error, %{reason: :inbox_unavailable}} =
             Messaging.inbox_page(f.reader.id, :notification, 10, nil)
    assert {:error, _} = Messaging.confirm_inbox(f.reader.id, reference)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.end_review_blocks(
                 lifecycle,
                 "platform",
                 [block.id],
                 Ecto.UUID.generate(),
                 "approved"
               )
             end)

    assert {:ok, ^proofs} = verify.(f.reader.id, [anchor])
    assert {:ok, %{entries: [%{id: ^display}]}} =
             Messaging.inbox_page(f.reader.id, :notification, 10, nil)

    revoke(f, f.reader, selected)
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
    assert {:ok, _} = EventHub.handoff(Subs.ResourceEvents.registry!(), event.id, %{})
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
  end

  test "原提及撤下只回落订阅，删除后撤回原发生", f do
    choose(f, f.reader)

    mention = %{
      "type" => "mention",
      "key" => "user:#{f.reader.login}",
      "children" => [%{"text" => f.reader.login}]
    }

    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [mention]}]))
    {comment, source} = create(f, body)
    consume(source, Subs.ResourceEvents.registry!(), :isolated_subs_resource)
    event = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: source.id)
    consume(event, Subs.ResourceEvents.registry!(), :isolated_subs_resource)
    assert reasons(comment, f.reader) == ["mention", "subscription"]
    assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(f.reader.id)

    assert {:ok, %{entries: [%{id: display}]}} =
             Messaging.inbox_page(f.reader.id, :mention, 10, nil)

    command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Comments.update_comment(comment, mock_comment("updated"), 1, f.actor, command)

    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    direct =
      Repo.get_by!(Event,
        type: "post_comment_noticed",
        operation_ref: source.operation_ref,
        suboperation_ref: "#{f.fact.scope_ref}:#{f.reader.id}"
      )

    recheck =
      Repo.get_by!(Event,
        type: "post_comment_notice_rechecked",
        operation_ref: receipt.operation_ref,
        causation_id: direct.id
      )

    consume(recheck, NoticeFact.registry!(), :post_comment_notice)
    assert reasons(comment, f.reader) == ["subscription"]
    assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(f.reader.id)

    assert {:ok, %{entries: [%{id: ^display, read_ref: reference}]}} =
             Messaging.inbox_page(f.reader.id, :notification, 10, nil)

    assert {:ok, %{state: :complete, affected_count: 1}} =
             Messaging.confirm_inbox(f.reader.id, reference)

    deleted = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Comments.delete_comment(comment, f.actor, deleted)
    recheck(deleted)
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
  end

  test "三页真实候选冻结原规则边界，晚选和撤权不扩大首发范围", f do
    selected =
      for _ <- 1..9 do
        {:ok, user} = db_insert(:user)
        {user, choose(f, user)}
      end

    {comment, root} = create(f, mock_comment("three pages"))
    registry = Subs.ResourceEvents.registry!()
    consume(root, registry, :isolated_subs_resource)
    assert length(matches(root)) == 4
    choose(f, f.reader)
    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})

    for count <- [8, 9] do
      page =
        Repo.one!(
          from(e in Event,
            where: e.type == "subs_post_resource_scan" and e.dispatch_status == :pending,
            where: e.operation_ref == ^root.operation_ref
          )
        )

      consume(page, registry, :isolated_subs_resource)
      assert length(matches(root)) == count
    end

    original = matches(root)
    assert Enum.map(original, & &1.recipient_id) == Enum.map(selected, fn {u, _} -> u.id end)
    assert Enum.all?(original, &(&1.resource_occurrence == Integer.to_string(comment.id)))
    assert Enum.all?(original, &(&1.occurrence_ref == root.causation_id))
    [{first, rule} | _] = selected
    revoke(f, first, rule)
    choose(f, first)

    for match <- Enum.reverse(original) do
      event =
        Repo.get_by!(Event,
          type: "subs_post_resource_matched",
          suboperation_ref: match.match_ref,
          causation_id: root.id
        )

      consume(event, registry, :isolated_subs_resource)
      assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
      assert {:ok, %{notification: total}} = NotificationRead.summary(match.recipient_id)
      assert total == if(match.recipient_id == first.id, do: 0, else: 1)
    end

    assert matches(root) == original
    assert {:ok, %{notification: 0}} = NotificationRead.summary(f.reader.id)
  end

  test "纯订阅者审核隐藏与恢复，保留同一已读历史和原 Match", f do
    selected = choose(f, f.reader)
    {comment, source} = create(f, mock_comment("review"))
    registry = Subs.ResourceEvents.registry!()
    consume(source, registry, :isolated_subs_resource)
    event = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: source.id)
    consume(event, registry, :isolated_subs_resource)
    [match] = matches(source)
    assert reasons(comment, f.reader) == ["subscription"]

    {:ok, reviewer} = db_insert(:user)

    %Passport.Model.GlobalPassport{}
    |> Passport.Model.GlobalPassport.changeset(%{
      user_id: reviewer.id,
      permissions: %{"review.platform.decide" => true}
    })
    |> Repo.insert!()

    authorize = fn ids ->
      query =
        CMS.Gate.scope(
          CMS.Model.Comment,
          f.reader,
          :read,
          CMS.Gate.Context.Scope.Comment.for_thread(:post, community_id: f.site.id)
        )

      visible =
        if Repo.exists?(from(c in query, where: c.id == ^comment.id)) do
          Repo.all(
            from(n in "notice_facts",
              where: n.id in ^ids and n.scope_ref == ^f.fact.scope_ref,
              where:
                n.recipient_id == ^f.reader.id and
                  n.occurrence_ref == ^Integer.to_string(comment.id),
              select: n.id
            ),
            prefix: "messaging"
          )
        else
          []
        end

      {:ok, 1, MapSet.new(visible)}
    end

    read = fn -> NotificationRead.page(f.reader.id, "notification", 10, nil, 1, authorize) end
    assert {:ok, %{entries: [%{id: id, read_ref: ref}]}} = read.()
    assert {:ok, 1} = NotificationRead.confirm(f.reader.id, ref, authorize)

    for action <- [:reject, :approve] do
      command = Ecto.UUID.generate()

      assert {:ok, _} =
               CMS.decide_review_target(
                 "comment:#{comment.id}",
                 "platform",
                 action,
                 reviewer,
                 command
               )

      if action == :reject, do: assert({:error, :unavailable} = read.())
      recheck(command)

      if action == :reject do
        assert {:ok, %{entries: []}} = read.()
        assert {:ok, %{entries: []}} = Messaging.inbox_page(f.reader.id, :notification, 10, nil)
      else
        assert {:ok, %{entries: [%{id: ^id, unread: false}]}} = read.()

        assert {:ok, %{entries: [%{id: ^id, read: true}]}} =
                 Messaging.inbox_page(f.reader.id, :notification, 10, nil)
      end
    end

    revoke(f, f.reader, selected)
    assert {:error, _} = NotificationRead.confirm(f.actor.id, ref, authorize)

    for {action, entries} <- [{:reject, []}, {:approve, [%{id: id, unread: false}]}] do
      command = Ecto.UUID.generate()

      assert {:ok, _} =
               CMS.decide_review_target(
                 "comment:#{comment.id}",
                 "platform",
                 action,
                 reviewer,
                 command
               )

      recheck(command)
      assert {:ok, %{entries: actual}} = read.()
      assert Enum.map(actual, &Map.take(&1, [:id, :unread])) == entries
    end

    assert [^match] = matches(source)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(f.reader.id)
  end

  test "解答采纳、替换和撤销各用实际 Activity 一次，回执及空操作不重复", f do
    {:ok, _} =
      CMS.Articles.set_cat(f.post.id, CMS.Artiment.Const.cat_map().qa, f.author, f.site.id)

    selected = choose(f, f.reader, :post_solution)
    {first, _} = create(f, mock_comment("first solution"))
    {second, _} = create(f, mock_comment("second solution"))
    registry = Subs.ResourceEvents.registry!()

    anchors =
      for {{action, comment, transition}, total} <-
            Enum.with_index(
              [
                {:accept_solution, first, :solution_accepted},
                {:accept_solution, second, :solution_replaced},
                {:revoke_solution, second, :solution_revoked}
              ],
              1
            ) do
        command = Ecto.UUID.generate()
        assert {:ok, _} = apply(CMS.Comments, action, [comment, f.author, command])
        assert {:ok, _} = apply(CMS.Comments, action, [comment, f.author, command])
        receipt = Repo.get_by!(CommandReceipt, command_id: command)

        log =
          Repo.get_by!(PostLog,
            article_id: f.post.id,
            operation_ref: receipt.operation_ref,
            action: transition
          )

        source =
          Repo.get_by!(Event,
            type: "subs_post_solution_scan",
            operation_ref: receipt.operation_ref
          )

        consume(source, registry, :isolated_subs_resource)
        [match] = matches(source)
        assert match.condition_option_type == :post_solution
        assert match.occurrence_ref == log.event_ref
        assert match.resource_occurrence == "solution:" <> log.event_ref
        assert match.source_event_id == source.id
        assert match.operation_ref == receipt.operation_ref
        match_ref = match.match_ref

        assert {:ok, %{^match_ref => proof}} =
                 Repo.transact_result(fn ->
                   Subs.verify_post_solutions_in_transaction(f.reader.id, [match.match_ref])
                 end)

        assert proof.fact.occurrence_ref == log.event_ref
        assert proof.fact.actor_id == f.author.id
        assert proof.match.condition_id == selected.condition_id

        assert {:error, :resource_unverified} =
                 Repo.transact_result(fn ->
                   Subs.verify_post_solutions_in_transaction(f.actor.id, [match.match_ref])
                 end)

        event = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: source.id)
        consume(event, registry, :isolated_subs_resource)
        assert {:ok, %{notification: ^total, mention: 0}} = NotificationRead.summary(f.reader.id)
        assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

        %{
          match_ref: match.match_ref,
          scope_ref: match.scope_ref,
          occurrence_ref: match.resource_occurrence,
          actor_id: f.author.id,
          occurred_at: match.occurred_at,
          generation: match.channel_generation
        }
      end

    verify = fn anchors ->
      Repo.transact_result(fn ->
        Subs.verify_post_solution_reads_in_transaction(f.reader.id, anchors)
      end)
    end

    assert {:ok, proofs} = verify.(anchors)
    assert map_size(proofs) == 3

    assert Enum.all?(proofs, fn {_, proof} ->
             proof.access == :public and proof.eligibility == :eligible
           end)

    [anchor | rest] = anchors

    assert {:error, :resource_unverified} =
             verify.([%{anchor | scope_ref: anchor.scope_ref + 1} | rest])

    initial = proofs[anchor.match_ref].match
    receipt = Repo.get_by!(CommandReceipt, operation_ref: initial.operation_ref)
    confirmation = receipt.confirmation
    wrong = put_in(confirmation, ["data", "comment_id"], to_string(second.id))

    {1, _} =
      Repo.update_all(from(r in CommandReceipt, where: r.id == ^receipt.id),
        set: [confirmation: wrong]
      )

    assert {:error, :resource_unverified} = verify.(anchors)

    missing = update_in(confirmation["data"], &Map.delete(&1, "comment_id"))

    {1, _} =
      Repo.update_all(from(r in CommandReceipt, where: r.id == ^receipt.id),
        set: [confirmation: missing]
      )

    assert {:error, :resource_unverified} = verify.(anchors)

    {1, _} =
      Repo.update_all(from(r in CommandReceipt, where: r.id == ^receipt.id),
        set: [confirmation: nil]
      )

    other = proofs[hd(rest).match_ref].match

    assert {1, _} =
             Repo.delete_all(
               from(r in CommandReceipt, where: r.operation_ref == ^other.operation_ref)
             )

    assert {:ok, ^proofs} = verify.(anchors)

    for match <- [initial, other] do
      assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)
    end

    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Comments.revoke_solution(second, f.author, command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    refute Repo.get_by(Event,
             type: "subs_post_solution_scan",
             operation_ref: receipt.operation_ref
           )

    assert {:ok, %{entries: [latest | _]}} =
             Messaging.inbox_page(f.reader.id, :notification, 10, nil)

    assert {:ok, %{unread_total_count: 3}} = Messaging.inbox_summary(f.reader.id)
    assert {:error, _} = Messaging.confirm_inbox(f.actor.id, latest.read_ref)
    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(f.reader.id, latest.read_ref)
    assert {:ok, %{affected_count: 0}} = Messaging.confirm_inbox(f.reader.id, latest.read_ref)
    assert {:ok, %{unread_total_count: 2}} = Messaging.inbox_summary(f.reader.id)

    revoke(f, f.reader, selected, :post_solution)
    assert {:ok, historical_proofs} = verify.(anchors)
    assert map_size(historical_proofs) == 3

    assert Enum.all?(historical_proofs, fn {_, proof} ->
             proof.access == :public and proof.eligibility == :terminated
           end)

    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)

    assert {:ok, %{entries: [%{id: id, read: true}]}} =
             Messaging.inbox_page(f.reader.id, :notification, 10, nil)

    assert id == latest.id
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(f.reader.id)

    {:ok, reviewer} = db_insert(:user)

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: reviewer.id,
      community_id: f.site.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    for {action, access, entries} <- [
          {:reject, :unavailable, []},
          {:approve, :public, [%{id: latest.id, read: true}]}
        ] do
      assert {:ok, _} =
               CMS.decide_review_target(
                 "article:#{f.post.id}",
                 "community:#{f.site.id}",
                 action,
                 reviewer,
                 Ecto.UUID.generate()
               )

      assert {:ok, proofs} = verify.(anchors)

      for anchor <- anchors do
        assert %{eligibility: :terminated, access: ^access, match: match} =
                 proofs[anchor.match_ref]

        assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)
      end

      assert {:ok, %{entries: actual}} = Messaging.inbox_page(f.reader.id, :notification, 10, nil)
      assert Enum.map(actual, &Map.take(&1, [:id, :read])) == entries
    end
  end

  test "删除当前解答从同一删除回执交接一次撤销，未采纳评论无解答发生", f do
    {:ok, _} =
      CMS.Articles.set_cat(f.post.id, CMS.Artiment.Const.cat_map().qa, f.author, f.site.id)

    choose(f, f.reader, :post_solution)
    {solution, _} = create(f, mock_comment("accepted"))
    {ordinary, _} = create(f, mock_comment("ordinary"))
    assert {:ok, _} = CMS.Comments.accept_solution(solution, f.author, Ecto.UUID.generate())
    registry = Subs.ResourceEvents.registry!()

    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Comments.delete_comment(solution, f.actor, command)
    assert {:ok, _} = CMS.Comments.delete_comment(solution, f.actor, command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    log = Repo.get_by!(PostLog, operation_ref: receipt.operation_ref, action: :solution_revoked)

    source =
      Repo.get_by!(Event, type: "subs_post_solution_scan", operation_ref: receipt.operation_ref)

    consume(source, registry, :isolated_subs_resource)
    [match] = matches(source)
    assert match.condition_option_type == :post_solution
    assert match.occurrence_ref == log.event_ref
    assert match.operation_ref == receipt.operation_ref
    delivery = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: source.id)
    consume(delivery, registry, :isolated_subs_resource)
    assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(f.reader.id)

    ordinary_command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Comments.delete_comment(ordinary, f.actor, ordinary_command)
    ordinary_receipt = Repo.get_by!(CommandReceipt, command_id: ordinary_command)

    refute Repo.get_by(Event,
             type: "subs_post_solution_scan",
             operation_ref: ordinary_receipt.operation_ref
           )
  end

  test "首次交接前撤权可重放且始终不建立站内成员", f do
    {:ok, _} =
      CMS.Articles.set_cat(f.post.id, CMS.Artiment.Const.cat_map().qa, f.author, f.site.id)

    rule = choose(f, f.reader, :post_solution)
    {comment, _} = create(f, mock_comment("revoked before delivery"))
    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Comments.accept_solution(comment, f.author, command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    registry = Subs.ResourceEvents.registry!()

    source =
      Repo.get_by!(Event, type: "subs_post_solution_scan", operation_ref: receipt.operation_ref)

    consume(source, registry, :isolated_subs_resource)
    [match] = matches(source)
    revoke(f, f.reader, rule, :post_solution)

    for _ <- 1..2 do
      assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)
    end

    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
  end

  test "缺少原 Post 首发凭据仍可删除已采纳评论且不派发解答", f do
    {:ok, _} =
      CMS.Articles.set_cat(f.post.id, CMS.Artiment.Const.cat_map().qa, f.author, f.site.id)

    {solution, _} = create(f, mock_comment("legacy solution"))
    assert {:ok, _} = CMS.Comments.accept_solution(solution, f.author, Ecto.UUID.generate())
    Repo.delete!(f.fact)

    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Comments.delete_comment(solution, f.actor, command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    assert Repo.get_by!(PostLog, operation_ref: receipt.operation_ref, action: :solution_revoked)

    refute Repo.get_by(Event,
             type: "subs_post_solution_scan",
             operation_ref: receipt.operation_ref
           )

    assert Repo.get_by!(CMS.Model.CommentLifecycle, comment_id: solution.id).state == :deleted
  end

  defp matches(root) do
    Repo.all(from(m in Match, where: m.source_event_id == ^root.id, order_by: m.condition_id))
  end

  defp choose(f, user, option \\ :post_comment) do
    assert {:ok, %{current: current}} =
             UpdatePost.execute(f.post, user, Ecto.UUID.generate(), %{
               action: :select,
               scope_ref: f.fact.scope_ref,
               option: option,
               subscription_id: 0,
               revision: 0
             })

    current
  end

  defp create(f, body) do
    command = Ecto.UUID.generate()

    create = fn ->
      CMS.Comments.create_comment(
        f.site,
        :post,
        article_inner_id(f.post, f.site),
        body,
        f.actor,
        command
      )
    end

    assert {:ok, comment} = create.()
    assert {:ok, %{id: id}} = create.()
    assert id == comment.id
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    opened =
      Repo.get_by!(Event, type: "post_comment_opened", operation_ref: receipt.operation_ref)

    source = Repo.get_by!(Event, type: "subs_post_resource_scan", causation_id: opened.id)
    {comment, source}
  end

  defp revoke(f, user, current, option \\ :post_comment) do
    command = Ecto.UUID.generate()

    assert {:ok, _} =
             UpdatePost.execute(f.post, user, command, %{
               action: :cancel,
               scope_ref: f.fact.scope_ref,
               option: option,
               subscription_id: current.subscription_id,
               revision: current.revision
             })

    recheck(command)
  end

  defp recheck(command) do
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(Event, type: "subs_match_recheck_scope", operation_ref: receipt.operation_ref)

    registry = PostPublicationJoint.registry!()
    consume(root, registry, :isolated_subs_recheck)

    for event <- Repo.all(from(e in Event, where: e.causation_id == ^root.id)) do
      consume(event, registry, :isolated_subs_recheck)
    end
  end

  defp consume(event, registry, listener) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: Atom.to_string(listener))
    assert {:ok, claim} = WorkItems.claim(work.id)
    assert {:ok, [%{status: :completed}]} = Runner.run(registry, listener, [claim])
  end

  defp reasons(comment, user) do
    Repo.all(
      from(n in "notice_facts",
        join: r in "notice_reasons",
        on: r.notice_id == n.id,
        where: n.recipient_id == ^user.id and n.occurrence_ref == ^Integer.to_string(comment.id),
        where: not is_nil(r.confirmed_at) and is_nil(r.revoked_at),
        order_by: r.type,
        select: r.type
      ),
      prefix: "messaging"
    )
  end
end
