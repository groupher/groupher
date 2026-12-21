Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/core-architecture/paths.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/capture.exs",
  __DIR__
)

defmodule InteractionA0.CoreArchitecture.ContractTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}

  alias CMS.Model.{
    ArticleBinding,
    ArticleUpvote,
    ArticleLifecycle,
    CommunityLifecycle,
    CommandReceipt
  }

  alias InteractionA0.Diagnostics.Capture
  @endpoint InteractionA0.Diagnostics.Endpoint
  @group if(System.get_env("A0_GROUP") == "g0-sql", do: :g0, else: :g4)
  @variant if(@group == :g0, do: :original, else: :fact_fused)
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 240_000

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  for variant <- [@variant] do
    test "#{variant} 完整选集逐分支与权限变化" do
      variant = unquote(variant)
      f = fixture()
      command = Ecto.UUID.generate()
      body = sampled(variant, "first_add", fn -> request(f, variant, :add, command) end)
      assert ok(body, :add)["reactionOutcome"] == "CHANGED"
      assert ok(body, :add)["interactionState"]["viewerHasUpvoted"]
      assert facts(f) == 1
      replay = sampled(variant, "replay", fn -> request(f, variant, :add, command) end)
      assert ok(replay, :add)["reactionOutcome"] == "CHANGED"
      assert facts(f) == 1
      unchanged = sampled(variant, "unchanged", fn -> request(f, variant, :add) end)
      assert ok(unchanged, :add)["reactionOutcome"] == "UNCHANGED"
      removed = sampled(variant, "first_remove", fn -> request(f, variant, :remove) end)
      refute ok(removed, :remove)["interactionState"]["viewerHasUpvoted"]
      assert facts(f) == 0
      # 旧命令的确认结果不变，但私人状态必须从当前Fact读取。
      recovered =
        sampled(variant, "old_add_replay_after_remove", fn ->
          request(f, variant, :add, command)
        end)

      assert ok(recovered, :add)["reactionOutcome"] == "CHANGED"
      refute ok(recovered, :add)["interactionState"]["viewerHasUpvoted"]
      assert facts(f) == 0
      if @group == :g4, do: assert(reliable_events(f) == 2)
      noop = sampled(variant, "unchanged_remove", fn -> request(f, variant, :remove) end)
      assert ok(noop, :remove)["reactionOutcome"] == "UNCHANGED"
      if @group == :g4, do: assert(reliable_events(f) == 2)

      id = Ecto.UUID.generate()

      rejected =
        sampled(variant, "anonymous_rejection", fn ->
          request(%{f | actor: nil}, variant, :add, id)
        end)

      assert rejected["errors"] not in [nil, []]
      refute receipt?(id)

      missing =
        sampled(variant, "missing_target", fn ->
          request(%{f | path: %{f.path | innerId: "99999999"}}, variant, :add)
        end)

      assert missing["errors"] not in [nil, []]

      id = Ecto.UUID.generate()

      if @group == :g4 do
        failed = sampled(variant, "rollback_after_fact", fn ->
          request(f, variant, :add, id, fail: true)
        end)
        assert failed["errors"] not in [nil, []]
        assert reliable_events(f) == 2
      else
        assert {:error, :interrupted} = Repo.transaction(fn ->
          assert ok(request(f, variant, :add, id), :add)["reactionOutcome"] == "CHANGED"
          Repo.rollback(:interrupted)
        end)
      end
      assert facts(f) == 0
      refute receipt?(id)
      stable = sampled(variant, "stable_add", fn -> request(f, variant, :add, id) end)
      assert ok(stable, :add)["reactionOutcome"] == "CHANGED"
      assert facts(f) == 1
      ok(request(f, variant, :remove), :remove)

      original_state =
        Repo.one!(
          from(l in CommunityLifecycle, where: l.community_id == ^f.community.id, select: l.state)
        )

      Repo.update_all(from(l in CommunityLifecycle, where: l.community_id == ^f.community.id),
        set: [state: :read_only]
      )

      id = Ecto.UUID.generate()

      denied =
        sampled(variant, "community_became_read_only", fn -> request(f, variant, :add, id) end)

      assert denied["errors"] not in [nil, []]
      assert facts(f) == 0
      refute receipt?(id)

      Repo.update_all(from(l in CommunityLifecycle, where: l.community_id == ^f.community.id),
        set: [state: original_state]
      )

      assert ok(request(f, variant, :add, id), :add)["reactionOutcome"] == "CHANGED"
      ok(request(f, variant, :remove), :remove)

      Repo.update_all(from(l in ArticleLifecycle, where: l.article_id == ^f.article.id),
        set: [state: :archived]
      )

      id = Ecto.UUID.generate()
      archived = sampled(variant, "article_archived", fn -> request(f, variant, :add, id) end)
      assert archived["errors"] not in [nil, []]
      assert facts(f) == 0
      refute receipt?(id)

      Repo.update_all(from(l in ArticleLifecycle, where: l.article_id == ^f.article.id),
        set: [state: :published]
      )

      assert {:ok, {:ok, _}} =
               Repo.transaction(fn ->
                 CMS.Articles.BindingTrashPersist.hide(f.article, f.community, f.owner)
               end)

      id = Ecto.UUID.generate()
      hidden = sampled(variant, "binding_hidden", fn -> request(f, variant, :add, id) end)
      assert hidden["errors"] not in [nil, []]
      assert facts(f) == 0
      refute receipt?(id)

      refute Repo.exists?(
               from(a in "pg_stat_activity",
                 where:
                   a.datname == fragment("current_database()") and
                     a.state == "idle in transaction"
               )
             )
    end
  end

  test "候选同命令竞争、同用户加撤、不同用户热点及分散" do
    f = fixture()
    variant = @variant
    id = Ecto.UUID.generate()

    same =
      parallel(for(_ <- 1..8, do: {:add, id}), fn {op, command} ->
        request_retry(f, variant, op, command, 0)
      end)

    assert Enum.all?(same, &(ok(&1, :add)["reactionOutcome"] == "CHANGED"))
    assert facts(f) == 1
    assert Repo.aggregate(from(r in CommandReceipt, where: r.command_id == ^id), :count) == 1

    races =
      for n <- 1..40, do: {if(rem(n, 2) == 0, do: :add, else: :remove), Ecto.UUID.generate()}

    all = parallel(races, fn {op, command} -> {op, request_retry(f, variant, op, command, 0)} end)

    assert Enum.all?(all, fn {op, body} ->
             ok(body, op)["reactionOutcome"] in ["CHANGED", "UNCHANGED"]
           end)

    refute ok(request(f, variant, :remove), :remove)["interactionState"]["viewerHasUpvoted"]
    assert facts(f) == 0
    refute ok(request(f, variant, :add, id), :add)["interactionState"]["viewerHasUpvoted"]

    actors = for _ <- 1..24, do: new_user()
    added = parallel(actors, fn actor -> request(%{f | actor: actor}, variant, :add) end)
    assert Enum.all?(added, &(ok(&1, :add)["reactionOutcome"] == "CHANGED"))

    assert Repo.aggregate(from(a in ArticleUpvote, where: a.article_id == ^f.article.id), :count) ==
             24

    separate = for _ <- 1..12, do: fixture()

    assert Enum.all?(
             parallel(separate, fn other -> request(other, variant, :add) end),
             &(ok(&1, :add)["reactionOutcome"] == "CHANGED")
           )

    assert Enum.all?(separate, &(facts(&1) == 1))
  end

  defp reliable_events(f) do
    Repo.aggregate(from(e in "a0_boundary_events",
      where: e.article_id == type(^f.article.id, Ecto.UUID) and e.actor_id == ^f.actor.id), :count)
  end

  defp sampled(variant, branch, run) do
    {body, sample} =
      Capture.capture("#{variant}/#{branch}", fn ->
        body = run.()
        body
      end)

    File.write!(
      System.fetch_env!("D12_CORRECTNESS_REPORT"),
      Jason.encode!(Map.merge(sample, %{variant: variant, branch: branch, response: body})) <>
        "\n",
      [:append]
    )

    body
  end

  defp parallel(items, run) do
    items
    |> Task.async_stream(run, max_concurrency: 12, timeout: 90_000, ordered: false)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  defp request_retry(f, variant, op, id, retries) do
    body = request(f, variant, op, id)

    case body["errors"] do
      [error] ->
        assert error["extensions"]["code"] == 4635
        assert error["extensions"]["retryable"] == true
        refute receipt?(id)
        assert retries < 10
        Process.sleep(min(20, Integer.pow(2, retries)))
        request_retry(f, variant, op, id, retries + 1)

      _ ->
        body
    end
  end

  defp request(f, variant, operation, id \\ Ecto.UUID.generate(), opts \\ []) do
    name = if operation == :add, do: "UpvotePost", else: "UndoUpvotePost"

    doc =
      opts[:document] ||
        File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), name <> ".graphql"))

    conn = if f.actor, do: simu_conn(:user, f.actor), else: simu_conn(:guest)

    conn
    |> put_private(:a0_group, @group)
    |> put_private(:d12_variant, variant)
    |> put_private(:d12_fail_after_fact, opts[:fail] || false)
    |> post("/graphql", %{
      query: doc,
      operationName: name,
      variables: %{article: f.path, commandId: id}
    })
    |> json_response(200)
  end

  defp ok(body, op) do
    assert body["errors"] in [nil, []], inspect(body["errors"])
    body["data"][if(op == :add, do: "upvotePost", else: "undoUpvotePost")]
  end

  defp facts(f),
    do:
      Repo.aggregate(
        from(a in ArticleUpvote,
          where: a.article_id == ^f.article.id and a.user_id == ^f.actor.id
        ),
        :count
      )

  defp receipt?(id), do: Repo.exists?(from(r in CommandReceipt, where: r.command_id == ^id))

  defp fixture do
    owner = new_user()
    actor = new_user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    {:ok, _} = InteractionA0.PriorState.template(article, actor)

    %{
      owner: owner,
      actor: actor,
      community: community,
      article: article,
      path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
    }
  end

  defp new_user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    {:ok, user} =
      db_insert(
        :user,
        mock_attrs(:user, %{
          login: "d12" <> String.slice(key, 0, 15),
          email: key <> "@example.test"
        })
      )

    user
  end
end
