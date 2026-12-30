defmodule GroupherServer.CMS.ProductionSeed.AcceptanceTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Accounts, CMS, Passport, Repo}
  alias CMS.ProductionSeed
  alias Passport.Model.GlobalPassport
  alias ProductionSeed.{Run, LoginGrant, Logins}
  alias Accounts.Model.{User, OauthProvider, BrowserSession}

  test "closed-out release no longer exposes CLI credential issuance", %{database: database} do
    output = "/tmp/production-seed-p7-#{Ecto.UUID.generate()}.json"

    assert {:error, :seed_unknown_command} =
             ProductionSeed.CLI.execute(%{
               "command" => "issue",
               "runId" => "first",
               "database" => database,
               "alias" => "author",
               "outputFile" => output
             })

    refute File.exists?(output)
  end

  setup do
    previous = System.get_env("PRODUCTION_SEED_ENABLED")
    System.put_env("PRODUCTION_SEED_ENABLED", "true")

    on_exit(fn ->
      if previous do
        System.put_env("PRODUCTION_SEED_ENABLED", previous)
      else
        System.delete_env("PRODUCTION_SEED_ENABLED")
      end
    end)

    %{database: Repo.config()[:database]}
  end

  test "requires explicit opt-in and actual database identity", %{database: db} do
    assert {:error, :seed_wrong_database} = ProductionSeed.bootstrap("first", "wrong-db")
    System.delete_env("PRODUCTION_SEED_ENABLED")
    assert {:error, :seed_disabled} = ProductionSeed.bootstrap("first", db)
    refute Repo.exists?(Run)
  end

  test "bootstrap refuses an unrecorded lord on a previously owned Community", %{database: db} do
    assert {:ok, manifest} = ProductionSeed.bootstrap("first", db)
    run = Repo.get_by!(Run, run_id: "first")

    run
    |> Ecto.Changeset.change(manifest: Map.delete(manifest, "communityAdmins"))
    |> Repo.update!()

    assert {:error, :seed_unexpected_permissions} = ProductionSeed.bootstrap("first", db)
  end

  test "legacy manifests fail closed before changing scoped authorization rows" do
    assert {:error, :seed_legacy_manifest_requires_p4c} =
             Repo.transaction(fn ->
               ProductionSeed.Bootstrap.apply(%{"passports" => %{}})
             end)
  end

  test "bootstrap is idempotent and isolates community/platform roles", %{database: db} do
    assert {:ok, manifest} = ProductionSeed.bootstrap("first", db)
    assert {:ok, ^manifest} = ProductionSeed.bootstrap("first", db)
    assert length(Map.values(manifest["users"])) == 8
    refute Repo.exists?(OauthProvider)

    assert get_in(manifest, [
             "globalPassports",
             "platform",
             "permissions",
             "review.platform.decide"
           ]) == true

    refute get_in(manifest, ["globalPassports", "platform", "isRoot"])

    refute get_in(manifest, ["globalPassports", "adminDev"])

    refute get_in(manifest, ["globalPassports", "adminMock"])
    assert get_in(manifest, ["communityAdmins", "dev", "isLord"])

    refute get_in(manifest, ["communityAdmins", "mock", "userId"]) ==
             manifest["users"]["adminDev"]

    assert {:error, :seed_other_run_active} = ProductionSeed.bootstrap("second", db)

    for slug <- ~w(dev mock tmp) do
      assert {:error, _} = CMS.Communities.NameRules.format_check(slug)
    end
  end

  test "unknown fixed user collision rolls back the whole run", %{database: db} do
    Repo.insert!(
      User.changeset(%User{}, %{login: "ps-author", avatar: "https://example.com/a.png"})
    )

    assert {:error, {:seed_user_collision, "author"}} = ProductionSeed.bootstrap("first", db)
    refute Repo.exists?(Run)
  end

  test "credentials are hashed, single-use, bounded, refreshable and revoked on close", %{
    database: db
  } do
    {:ok, _} = ProductionSeed.bootstrap("first", db)
    {:ok, grant} = Logins.issue("first", "author", db)
    refute Repo.one!(LoginGrant).digest == grant.credential
    assert {:ok, result} = Logins.redeem(grant.credential)
    session = Repo.get_by!(BrowserSession, ref: result.browser_session_ref)
    assert DateTime.compare(session.absolute_expires_at, Repo.one!(Run).expires_at) == :eq
    assert {:error, :seed_invalid_credential} = Logins.redeem(grant.credential)
    assert {:ok, _} = GroupherServer.Accounts.Profiles.BrowserSessions.refresh(session.ref)
    assert {:ok, _} = Logins.close("first", db)
    assert {:error, _} = GroupherServer.Accounts.Profiles.BrowserSessions.refresh(session.ref)
    assert Repo.get_by!(BrowserSession, ref: session.ref).revoked_reason == "seed_run_closed"
    assert {:ok, _} = Logins.close("first", db)
  end

  test "expiry and unknown aliases cannot create sessions", %{database: db} do
    {:ok, manifest} = ProductionSeed.bootstrap("first", db)
    user_id = manifest["users"]["author"]
    assert {:error, :seed_unknown_alias} = Logins.issue("first", "random", db)
    {:ok, grant} = Logins.issue("first", "author", db)

    Repo.one!(LoginGrant)
    |> Ecto.Changeset.change(expires_at: ~U[2000-01-01 00:00:00Z])
    |> Repo.update!()

    assert {:error, :seed_invalid_credential} = Logins.redeem(grant.credential)
    refute Repo.exists?(from(s in BrowserSession, where: s.user_id == ^user_id))
  end

  test "Node artifact seeds six node types and retries without duplicates", %{database: db} do
    {:ok, _} = ProductionSeed.bootstrap("content", db)
    path = seed_artifact("content")
    assert {:ok, manifest} = ProductionSeed.Content.apply("content", db, path)
    assert Map.has_key?(manifest["resources"], "CM")
    assert Map.has_key?(manifest["resources"], "TX")
    doc = manifest["resources"]["DX"]
    site = Repo.get!(CMS.Model.Community, manifest["communities"]["dev"])
    assert {:ok, target} = CMS.Docs.Collections.target(site, doc["collectionId"])

    assert Repo.get_by!(CMS.Model.DocsTreeNode,
             collection_id: target.docs_collection_id,
             doc_id: doc["articleId"],
             stage: :public
           )

    assert {:ok, ^manifest} = ProductionSeed.Content.apply("content", db, path)
    manifest_file = Path.join(System.tmp_dir!(), "seed-manifest-#{Ecto.UUID.generate()}.json")
    reference_file = manifest_file <> ".references.json"

    on_exit(fn ->
      File.rm(manifest_file)
      File.rm(reference_file)
    end)

    File.write!(manifest_file, Jason.encode!(manifest))

    {output, code} =
      System.cmd(
        "pnpm",
        [
          "--filter",
          "@groupher/backend-auth",
          "exec",
          "tsx",
          "../../scripts/production-seed-links.mts",
          manifest_file,
          reference_file
        ],
        cd: Path.expand("../../../../..", __DIR__),
        stderr_to_stdout: true
      )

    assert code == 0, output
    assert {:ok, linked} = ProductionSeed.References.apply("content", db, reference_file)
    assert length(linked["expectedEdges"]) == 27
    comment_id = to_string(linked["resources"]["CM"]["commentId"])

    event =
      Repo.one!(
        from(e in CMS.Outbox.Event,
          where: e.event == "comment.updated" and e.resource_id == ^comment_id
        )
      )

    assert event.data["community_id"] == linked["communities"]["dev"]

    cloudflare = GroupherServer.PublicCache.Cloudflare
    previous = Application.fetch_env(:groupher_server, cloudflare)

    Application.put_env(:groupher_server, cloudflare,
      zone_id: "test",
      api_token: "test",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      case previous do
        {:ok, config} -> Application.put_env(:groupher_server, cloudflare, config)
        :error -> Application.delete_env(:groupher_server, cloudflare)
      end
    end)

    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{"success" => true}))

    assert {:ok, :pass} =
             CMS.Outbox.Workflow.Comment.perform(%Oban.Job{
               args: %{"event_id" => event.id},
               attempt: 1,
               max_attempts: 8
             })

    assert {:ok, ^linked} = ProductionSeed.References.apply("content", db, reference_file)

    old_tmp = linked["communities"]["tmp"]
    assert {:ok, _} = ProductionSeed.Cleanup.delete_tmp("content", db)
    refute Repo.get(CMS.Model.Community, old_tmp)
    assert Repo.get(CMS.Model.Comment, linked["resources"]["deleteProbeComment"]["commentId"])
    probe_comment_id = linked["resources"]["deleteProbeComment"]["commentId"]

    created_event =
      Repo.one!(
        from(e in CMS.Outbox.Event,
          where: e.event == "comment.post_created" and e.data["comment_id"] == ^probe_comment_id
        )
      )

    assert {:ok, :pass} =
             CMS.Outbox.Workflow.Comment.perform(%Oban.Job{
               args: %{"event_id" => created_event.id},
               attempt: 1,
               max_attempts: 8
             })

    assert Repo.get!(CMS.Outbox.Event, created_event.id).status == :done
    {:ok, after_delete} = ProductionSeed.report("content", db)
    assert String.starts_with?(after_delete["resources"]["deleteProbe"]["url"], "/mock/")
    {:ok, rebuilt} = ProductionSeed.bootstrap("content", db)
    assert rebuilt["communities"]["tmp"] != old_tmp
    assert {:ok, _} = ProductionSeed.Content.apply("content", db, path)
  end

  test "tmp is physically deleted and remains reserved across controlled recreation", %{
    database: db
  } do
    {:ok, manifest} = ProductionSeed.bootstrap("tmp-probe", db)
    assert {:ok, _} = ProductionSeed.Cleanup.delete_tmp("tmp-probe", db)
    refute Repo.get(CMS.Model.Community, manifest["communities"]["tmp"])
    assert {:error, _} = CMS.Communities.NameRules.format_check("tmp")
    assert {:ok, rebuilt} = ProductionSeed.bootstrap("tmp-probe", db)
    assert rebuilt["communities"]["tmp"] != manifest["communities"]["tmp"]
  end

  test "cleanup requires a current report and cannot revoke a different active run", %{
    database: db
  } do
    {:ok, manifest} = ProductionSeed.bootstrap("first", db)
    {:ok, plan} = ProductionSeed.Cleanup.report("first", db, "retain")

    assert {:error, :seed_stale_cleanup_report} =
             ProductionSeed.Cleanup.apply("first", db, "retain", "wrong")

    assert {:ok, _} = ProductionSeed.Cleanup.apply("first", db, "retain", plan.report_digest)
    assert {:ok, _} = ProductionSeed.Cleanup.verify("first", db, "retain")
    {:ok, next} = ProductionSeed.bootstrap("second", db)
    assert next["users"] == manifest["users"]

    assert {:error, :seed_other_run_active} =
             ProductionSeed.Cleanup.apply("first", db, "retain", plan.report_digest)
  end

  test "purge refuses to delete shared Article history", %{database: db} do
    {:ok, _} = ProductionSeed.bootstrap("purge", db)
    path = seed_artifact("purge")
    {:ok, manifest} = ProductionSeed.Content.apply("purge", db, path)
    {:ok, plan} = ProductionSeed.Cleanup.report("purge", db, "purge")
    assert plan.blockers == []

    assert {:error,
            {:seed_cleanup_domain_failed, "permanent-post",
             %ErrorCat.Error{
               reason: :article_history_protected
             }}} =
             ProductionSeed.Cleanup.apply("purge", db, "purge", plan.report_digest)

    shared_id = manifest["resources"]["shared"]["articleId"]
    assert Repo.get(CMS.Model.Article, shared_id)
    assert Repo.get(CMS.Model.ArticlePublic, shared_id)
    assert Repo.get_by!(CMS.Model.ArticleLifecycle, article_id: shared_id).state == :published

    assert Repo.aggregate(
             from(b in CMS.Model.ArticleBinding, where: b.article_id == ^shared_id),
             :count
           ) == 2

    assert {:error, %{reason: :seed_cleanup_incomplete}} =
             ProductionSeed.Cleanup.verify("purge", db, "purge")
  end

  test "public GraphQL callers cannot redeem an issued credential", %{database: db} do
    {:ok, manifest} = ProductionSeed.bootstrap("first", db)
    user_id = manifest["users"]["author"]
    {:ok, grant} = Logins.issue("first", "author", db)
    login_grant = Repo.get_by!(LoginGrant, user_id: user_id)
    {:ok, outsider} = db_insert(:user)
    assert {:ok, _} = Accounts.Profiles.BrowserSessions.create(outsider)

    query =
      "mutation($credential: String!) { redeemProductionSeedLogin(credential: $credential) { accessToken } }"

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(query, GroupherServerWeb.Schema,
               variables: %{"credential" => grant.credential}
             )

    refute Repo.exists?(from(s in BrowserSession, where: s.user_id == ^user_id))
    assert %{consumed_at: nil, session_ref: nil} = Repo.get!(LoginGrant, login_grant.id)
  end

  test "unexpected typed global grants are reported and never erased", %{database: db} do
    {:ok, manifest} = ProductionSeed.bootstrap("roles", db)
    passport = Repo.get_by!(GlobalPassport, user_id: manifest["users"]["platform"])

    Repo.update_all(
      from(p in GlobalPassport, where: p.id == ^passport.id),
      set: [permissions: Map.put(passport.permissions, "post.community.mirror", true)]
    )

    {:ok, report} = ProductionSeed.Cleanup.report("roles", db, "retain")
    assert :seed_permissions_changed in report.blockers

    assert {:error, {:seed_cleanup_blocked, _}} =
             ProductionSeed.Cleanup.apply("roles", db, "retain", report.report_digest)

    assert {:error, :seed_unexpected_permissions} = ProductionSeed.bootstrap("roles", db)
    assert Repo.get!(GlobalPassport, passport.id).permissions["post.community.mirror"]
  end

  test "public create and both rename paths reject protected slugs", %{database: db} do
    {:ok, manifest} = ProductionSeed.bootstrap("reserved", db)
    set_seed_system_root!("reserved", "adminDev")
    actor = Repo.get!(User, manifest["users"]["adminDev"])

    for slug <- ~w(dev mock tmp) do
      assert {:error, %{reason: :reserved_slug}} =
               CMS.Communities.create(
                 %{
                   slug: slug,
                   title: "Reserved",
                   desc: "Rejected",
                   logo: "https://example.com/logo.png"
                 },
                 actor,
                 Ecto.UUID.generate()
               )
    end

    {:ok, ordinary} = mock_community(actor)

    for slug <- ~w(dev mock tmp) do
      assert {:error, %{reason: :reserved_slug}} =
               CMS.Communities.update(ordinary, %{slug: slug}, actor, Ecto.UUID.generate())

      assert {:error, %{reason: :reserved_slug}} =
               CMS.Dashboard.update(
                 ordinary,
                 :base_info,
                 %{slug: slug},
                 actor,
                 Ecto.UUID.generate()
               )
    end

    dev = Repo.get!(CMS.Model.Community, manifest["communities"]["dev"])

    assert {:error, %{reason: :reserved_slug}} =
             CMS.Communities.update(dev, %{slug: "renamed-seed"}, actor, Ecto.UUID.generate())

    assert {:ok, _} =
             CMS.Communities.update(
               dev,
               %{slug: "dev", desc: "Updated without rename"},
               actor,
               Ecto.UUID.generate()
             )
  end

  defp set_seed_system_root!(run_id, alias_name) do
    run = Repo.get_by!(Run, run_id: run_id)
    user_id = get_in(run.manifest, ["users", alias_name])

    (Repo.get_by(GroupherServer.Passport.Model.GlobalPassport, user_id: user_id) ||
       %GroupherServer.Passport.Model.GlobalPassport{})
    |> GroupherServer.Passport.Model.GlobalPassport.changeset(%{user_id: user_id, is_root: true})
    |> Repo.insert_or_update!()
  end

  defp seed_artifact(run_id) do
    file = Path.join(System.tmp_dir!(), "production-seed-bodies-#{Ecto.UUID.generate()}.json")
    on_exit(fn -> File.rm(file) end)

    {output, code} =
      System.cmd(
        "pnpm",
        [
          "--filter",
          "@groupher/backend-auth",
          "exec",
          "tsx",
          "../../scripts/production-seed-bodybags.mts",
          run_id,
          file
        ],
        cd: Path.expand("../../../../..", __DIR__),
        stderr_to_stdout: true
      )

    assert code == 0, output
    file
  end
end
