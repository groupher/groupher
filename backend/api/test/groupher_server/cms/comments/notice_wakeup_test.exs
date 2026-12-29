defmodule GroupherServer.Test.CMS.Comments.NoticeWakeupTest do
  @moduledoc "普通评论和回复的原事件交接、唤醒合并与失败恢复。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{EventHub, Jobs, Messaging, Performance}
  alias CMS.Model.ArticleBinding
  alias EventHub.Model.Event
  alias Performance.SqlCapture

  setup do
    keys = [:env, :event_hub_live_scopes, :event_hub_signals]
    saved = Map.new(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      for {key, value} <- saved do
        case value do
          :error -> Application.delete_env(:groupher_server, key)
          {:ok, setting} -> Application.put_env(:groupher_server, key, setting)
        end
      end

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions
    ])

    Application.put_env(:groupher_server, :event_hub_signals, false)
    EventHub.install_registry!()

    {:ok, owner} = db_insert(:user)
    {:ok, member} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("initial")))

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: site.id)
    Application.put_env(:groupher_server, :env, :dev)
    %{owner: owner, member: member, site: site, inner_id: binding.inner_id}
  end

  test "正文提及和直属回复共用一次唤醒，重放不重复投递", f do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    assert {:ok, %{enabled: true, generation: 0}} = Messaging.direct_preferences(f.member)

    {result, sample} =
      SqlCapture.capture("comment_notice", "wake", fn -> mention(f, Ecto.UUID.generate()) end)

    assert {:ok, mention} = result

    IO.inspect({SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
      label: "comment wake SQL"
    )

    assert [wake] = wakeups(f)
    assert {:ok, parent} = comment(f, f.member, plain())

    command = Ecto.UUID.generate()
    reply = fn -> CMS.Comments.reply_comment(parent, plain(), f.owner, command) end
    assert {:ok, first} = reply.()
    assert {:ok, replay} = reply.()
    assert first.id == replay.id

    ids = Enum.map([mention, first], &Integer.to_string(&1.id))

    sources =
      Repo.all(
        from(e in Event,
          where:
            e.type == "post_comment_noticed" and
              fragment("?->>'comment_id'", e.payload) in ^ids,
          select: {e.id, e.dispatch_status}
        )
      )

    assert length(sources) == 2
    assert Enum.all?(sources, &match?({_, :pending}, &1))
    assert [^wake] = wakeups(f)

    assert {1, _} =
             Repo.update_all(from(j in Oban.Job, where: j.id == ^wake.id),
               set: [state: "executing"]
             )

    assert {:ok, _} = Jobs.EventHubWake.perform(wake)

    worker =
      Repo.get_by!(Oban.Job,
        worker: "GroupherServer.Jobs.EventHubConsume",
        args: %{"listener" => "post_comment_notice", "partition" => 0, "isolated" => false}
      )

    assert {:ok, _} = Jobs.EventHubConsume.perform(worker)
    assert {:ok, %{id: id}} = reply.()
    assert id == first.id
    assert [%{id: wake_id}] = wakeups(f)
    assert wake_id == wake.id

    for stream <- [:mention, :notification] do
      assert {:ok, %{entries: [%{read_ref: ref}]}} =
               Messaging.inbox_page(f.member.id, stream, 10, nil)

      assert is_binary(ref)
    end
  end

  test "外层回滚不留下唤醒，调度不可用时由持久来源补扫", f do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    command = Ecto.UUID.generate()

    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               assert {:ok, _} = mention(f, command)
               assert wakeups(f) == []
               {:error, :rollback}
             end)

    assert wakeups(f) == []
    assert is_nil(Repo.get_by(CMS.Model.CommandReceipt, command_id: command))
    stop_supervised!(Oban)
    assert {:ok, created} = mention(f, command)
    assert {:ok, replayed} = mention(f, command)
    assert created.id == replayed.id
    assert wakeups(f) == []
    assert {:ok, roles} = EventHub.sweep(EventHub.registry!())
    assert Enum.any?(roles, &(&1.listener == "post_comment_notice"))
  end

  defp mention(f, command_id) do
    text = %{type: "mention", key: "user:#{f.member.login}", children: [%{text: f.member.login}]}

    body =
      mock_body_bag(Jason.encode!([%{type: "p", children: [%{text: "Inbox mention "}, text]}]))

    CMS.Comments.create_comment(f.site, :post, f.inner_id, body, f.owner, command_id)
  end

  defp comment(f, actor, body) do
    CMS.Comments.create_comment(f.site, :post, f.inner_id, body, actor, Ecto.UUID.generate())
  end

  defp plain, do: mock_body_bag(mock_rich_text("Question for the author"))

  defp wakeups(f) do
    users = Enum.map([f.owner, f.member], &Integer.to_string(&1.id))

    operations =
      from(r in CMS.Model.CommandReceipt,
        where: r.initiator_key in ^users,
        select: type(r.operation_ref, :string)
      )

    Repo.all(
      from(j in Oban.Job,
        where: j.worker == "GroupherServer.Jobs.EventHubWake",
        where: fragment("?->>'operation_ref'", j.args) in subquery(operations)
      )
    )
  end
end
