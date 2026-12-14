defmodule GroupherServer.Test.Observer.McpProductTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}
  alias GroupherServer.Auth.Actor
  alias GroupherServer.Observer.Findings.{Model.Finding, Window}
  alias GroupherServer.Observer.Mcp.Product
  alias GroupherServer.Passport.Model.GlobalPassport

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    give_platform_manage(owner)
    %{owner: owner, actor: %Actor{user: owner}, community: community, finding: finding()}
  end

  test "publishes only the reviewed public text and recovers the same link across retries",
       fixture do
    %{actor: actor, finding: finding, community: community} = fixture

    assert {:ok, draft} =
             Product.preview(actor, finding.finding_id, community.slug, :feedback_post, nil)

    args = args(fixture, :feedback_post, nil, draft)

    assert {:error, :invalid_mcp_product_preview} =
             Product.commit(actor, %{args | preview_token: "forged"})

    salt = "mcp-finding-product-preview-v1"

    assert {:ok, digest} =
             Phoenix.Token.verify(GroupherServerWeb.Endpoint, salt, draft.preview_token)

    expired =
      Phoenix.Token.sign(GroupherServerWeb.Endpoint, salt, digest,
        signed_at: System.system_time(:second) - 90_000
      )

    assert {:error, :invalid_mcp_product_preview} =
             Product.commit(actor, %{args | preview_token: expired})

    assert {:ok, created} = profile("feedback_publish", fn -> Product.commit(actor, args) end)
    assert created.product_type == :feedback_post
    assert created.href =~ "/#{community.slug}/post/"
    assert {:ok, ^created} = profile("receipt_replay", fn -> Product.commit(actor, args) end)
    assert {:ok, ^created} = Product.commit(actor, %{args | command_id: Ecto.UUID.generate()})
    assert {:ok, [^created]} = Product.links(finding.finding_id)
    id = finding.finding_id

    assert {:ok, %{^id => [^created]}} =
             profile("batch_links", fn -> Product.links_for([id, Ecto.UUID.generate()]) end)

    assert {:ok, article} = CMS.front_desk_article(created.target_ref, mode: :internal)
    assert {:ok, snapshot} = CMS.Articles.Public.get(article)
    assert snapshot.title == draft.title
    assert draft.title == "community_analysis_overview 分析维度反馈"
    assert snapshot.digest =~ draft.body
    refute snapshot.digest =~ finding.finding_id
    refute snapshot.digest =~ finding.title

    {:ok, other} = mock_community(fixture.owner)

    assert {:ok, other_draft} =
             Product.preview(actor, finding.finding_id, other.slug, :feedback_post, nil)

    other_args = %{args | community_slug: other.slug, preview_token: other_draft.preview_token}
    assert {:error, _} = Product.commit(actor, other_args)
    assert {:ok, [^created]} = Product.links(finding.finding_id)
  end

  test "rejects a changed Finding and rolls its child publication back with the caller transaction",
       fixture do
    %{actor: actor, finding: finding, community: community} = fixture

    assert {:ok, stale} =
             Product.preview(actor, finding.finding_id, community.slug, :feedback_post, nil)

    finding
    |> Ecto.Changeset.change(reason: "another-private-operator-reason")
    |> Repo.update!()

    assert {:error, :invalid_mcp_product_preview} =
             Product.commit(actor, args(fixture, :feedback_post, nil, stale))

    assert {:ok, current} =
             Product.preview(actor, finding.finding_id, community.slug, :feedback_post, nil)

    assert current.title == "community_analysis_overview 参数校验反馈"
    refute current.body =~ "another-private-operator-reason"
    args = args(fixture, :feedback_post, nil, current)

    assert {:error, :simulate_outer_failure} =
             Repo.transaction(fn ->
               assert {:ok, link} = Product.commit(actor, args)
               send(self(), {:uncommitted_article, link.target_ref})
               Repo.rollback(:simulate_outer_failure)
             end)

    assert_receive {:uncommitted_article, rolled_back}
    assert {:error, _} = CMS.front_desk_article(rolled_back, mode: :internal)
    assert {:ok, []} = Product.links(finding.finding_id)
    assert {:ok, link} = Product.commit(actor, args)
    refute link.target_ref == rolled_back
  end

  test "binds existing Roadmap and Changelog targets through community Gate without rewriting them",
       fixture do
    %{owner: owner, actor: actor, finding: finding, community: community} = fixture
    {_, post, _, _} = mock_article(:post, community, owner)
    {_, changelog, _, _} = mock_article(:changelog, community, owner)

    assert {:ok, ticket} =
             CMS.create_ticket_from_post(
               community,
               post.id,
               %{title: "Roadmap item", digest: "Synthetic summary"},
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, original_ticket} = CMS.internal_ticket(community, ticket.id, owner)
    assert {:ok, original_changelog} = CMS.Articles.Public.get(changelog)

    assert {:error, _} =
             Product.preview(actor, finding.finding_id, community.slug, :changelog, post.id)

    for {type, id, path} <- [
          {:roadmap, ticket.id, "/kanban/ticket/#{ticket.id}"},
          {:changelog, changelog.id, "/changelog/"}
        ] do
      assert {:ok, draft} = Product.preview(actor, finding.finding_id, community.slug, type, id)

      assert {:ok, link} =
               profile(Atom.to_string(type), fn ->
                 Product.commit(actor, args(fixture, type, id, draft))
               end)

      assert link.target_ref == id
      assert link.href =~ path
    end

    assert {:ok, unchanged} = CMS.internal_ticket(community, ticket.id, owner)
    assert unchanged.workflow_version == original_ticket.workflow_version
    assert {:ok, same_changelog} = CMS.Articles.Public.get(changelog)
    assert same_changelog.snapshot_id == original_changelog.snapshot_id

    {:ok, other_owner} = db_insert(:user)
    give_platform_manage(other_owner)
    {:ok, other_community} = mock_community(other_owner)

    assert {:error, _} =
             Product.preview(actor, finding.finding_id, other_community.slug, :roadmap, ticket.id)

    assert {:error, _} =
             Product.preview(
               %Actor{user: other_owner},
               finding.finding_id,
               community.slug,
               :changelog,
               changelog.id
             )
  end

  test "requires current global management permission and binds the preview to its actor",
       fixture do
    %{actor: actor, finding: finding, community: community} = fixture
    {:ok, other} = db_insert(:user)
    Repo.insert!(%GlobalPassport{user_id: other.id, permissions: %{"mcp.insights.read" => true}})

    assert {:error, :permission_denied} =
             Product.preview(
               %Actor{user: other},
               finding.finding_id,
               community.slug,
               :feedback_post,
               nil
             )

    assert {:ok, draft} =
             Product.preview(actor, finding.finding_id, community.slug, :feedback_post, nil)

    Repo.delete!(Repo.get_by!(GlobalPassport, user_id: fixture.owner.id))

    assert {:error, :permission_denied} =
             Product.commit(actor, args(fixture, :feedback_post, nil, draft))
  end

  defp give_platform_manage(user) do
    Repo.insert!(%GlobalPassport{
      user_id: user.id,
      permissions: %{"mcp.insights.read" => true, "mcp.insights.manage" => true}
    })
  end

  defp args(fixture, type, target, preview) do
    %{
      finding_id: fixture.finding.finding_id,
      community_slug: fixture.community.slug,
      product_type: type,
      target_ref: target,
      command_id: Ecto.UUID.generate(),
      preview_token: preview.preview_token
    }
  end

  defp profile(label, execute) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.capture_sql/4, {self(), id})

    try do
      {elapsed, result} = :timer.tc(execute)
      samples = sql_samples(id, [])

      if label == "receipt_replay" do
        refute Enum.any?(samples, fn {query, _} ->
                 String.starts_with?(query, "INSERT") and
                   String.contains?(query, [
                     ~s("observer"."mcp_product_links"),
                     ~s("cms"."articles")
                   ])
               end)
      end

      if label == "batch_links", do: assert(length(samples) == 1)

      if System.get_env("MCP_OBSERVER_SQL_EVIDENCE") == "1" do
        database = samples |> Enum.map(&elem(&1, 1)) |> Enum.sum()

        IO.puts(
          "MCP_PRODUCT_SQL #{label} queries=#{length(samples)} database_us=#{database} elapsed_us=#{elapsed}"
        )
      end

      result
    after
      :telemetry.detach(id)
    end
  end

  @doc false
  def capture_sql(_, timing, %{query: query}, {owner, id}) when self() == owner do
    send(owner, {id, query, System.convert_time_unit(timing.query_time, :native, :microsecond)})
  end

  def capture_sql(_, _, _, _), do: :ok

  defp sql_samples(id, samples) do
    receive do
      {^id, query, time} -> sql_samples(id, [{query, time} | samples])
    after
      0 -> samples
    end
  end

  defp finding do
    {:ok, scope} = Window.identity(:global)
    now = DateTime.utc_now(:second)
    start = DateTime.add(now, -60, :second)

    Repo.insert!(%Finding{
      environment: scope.environment,
      scope_key: scope.scope_key,
      source: "mcp",
      component: "community_analysis_overview",
      detector: "mcp_parameter_error",
      detector_version: 1,
      reason: "dimension:invalid_enum",
      title: "Private operator context",
      occurrences: 1,
      metrics: %{},
      evidence_refs: [],
      first_seen_at: start,
      last_seen_at: start,
      computed_at: now,
      window_from: start,
      window_until: now,
      ingested_before: now
    })
  end
end
