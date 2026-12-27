defmodule GroupherServer.Test.CMS.Review.RecoveryTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Model.{ArticleLifecycle, ArticlePublic, ArtimentReview}
  alias CMS.Outbox.{Event, Retry}

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    {community, article, _, actor} = mock_article(:post)
    %{community: community, article: article, root: actor}
  end

  test "审核请求与可靠唤醒同事务，重放及补扫只保留一个原意图", ctx do
    attrs = %{
      target_type: :article,
      article_id: ctx.article.id,
      community_id: ctx.community.id,
      operation_ref: Ecto.UUID.generate(),
      policy_snapshot: %{review_mode: "immediate"},
      payload: %{
        "text" => %{"title" => "Review", "body" => "Current public content"},
        "images" => [%{asset_id: 41, immutable_version: "sha256:original"}]
      }
    }

    create = fn -> CMS.Review.Requests.create_in_transaction(attrs, %{directed: true}) end

    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               {:ok, _} = create.()
               {:error, :rollback}
             end)

    refute Repo.exists?(from(r in ArtimentReview, where: r.operation_ref == ^attrs.operation_ref))
    refute Repo.exists?(from(e in Event, where: e.operation_ref == ^attrs.operation_ref))

    assert {:error, :handoff_unverified} =
             Repo.transact_result(fn ->
               CMS.Review.Requests.create_in_transaction(attrs, %{
                 directed: true,
                 defer_wakeup: true
               })
             end)

    assert {:ok, request} = Repo.transact_result(create)
    event = Repo.get_by!(Event, event: "cms.artiment_review", resource_id: request.id)
    assert {:ok, ^event} = Repo.transact_result(fn -> CMS.Review.handoff_review(request) end)

    assert [%{"asset_id" => 41, "immutable_version" => "sha256:original"}] =
             Repo.get!(ArtimentReview, request.id).payload["images"]

    changed = put_in(request.payload["images"], [%{asset_id: 41, immutable_version: "other"}])
    ambiguous = put_in(request.payload["images"], [%{:asset_id => 41, "asset_id" => 41}])

    for invalid <- [changed, ambiguous, %{request | policy_snapshot: %{review_mode: "other"}}] do
      assert {:error, :handoff_unverified} =
               Repo.transact_result(fn -> CMS.Review.verify_review(invalid) end)
    end

    jobs = from(j in Oban.Job, where: j.args["event_id"] == ^event.id)
    assert Repo.aggregate(jobs, :count) == 1

    assert {:error, :handoff_unverified} =
             Repo.transact_result(fn -> CMS.Review.verify_review(%{request | payload: %{}}) end)

    Repo.delete_all(jobs)

    assert {:error, :handoff_unverified} =
             Repo.transact_result(fn -> CMS.Review.verify_review(request) end)

    Repo.update!(
      Ecto.Changeset.change(event, available_at: DateTime.add(DateTime.utc_now(:second), -600))
    )

    previous = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      assert {:ok, _} = CMS.reconcile_outbox_schedules()
      assert {:ok, _} = CMS.reconcile_outbox_schedules()
      assert Repo.aggregate(jobs, :count) == 1

      assert {:ok, :registered} =
               Repo.transact_result(fn -> CMS.Review.verify_review(request) end)

      Repo.update!(Ecto.Changeset.change(request, state: :running))

      assert {:error, :handoff_unverified} =
               Repo.transact_result(fn -> CMS.Review.verify_review(request) end)

      assert {:ok, :pass} =
               GroupherServer.Jobs.CMSArtimentReview.perform(%Oban.Job{
                 args: %{"event_id" => event.id},
                 attempt: 1,
                 max_attempts: 3
               })

      assert %{status: :failed, last_error_code: "external_unknown", failure_generation: 1} =
               Repo.get!(Event, event.id)

      assert {:error, :external_outcome_frozen} = recover(ctx, event)
      refute Repo.exists?(from(r in Retry, where: r.event_id == ^event.id))

      assert {:error, :outbox_event_failed} =
               CMS.Outbox.execute(event.id, fn _ -> flunk("不能再次提交") end)
    after
      Application.put_env(:groupher_server, :env, previous)
    end
  end

  test "图片签名失败回滚领取，保留原审核请求及恢复资格", ctx do
    attrs = %{
      target_type: :article,
      article_id: ctx.article.id,
      community_id: ctx.community.id,
      operation_ref: Ecto.UUID.generate(),
      policy_snapshot: %{"review_mode" => "immediate"},
      payload: %{
        "text" => %{"title" => "Review", "body" => "Current public content"},
        "images" => [%{asset_id: -1, immutable_version: "sha256:missing"}]
      }
    }

    {:ok, request} =
      Repo.transact_result(fn ->
        CMS.Review.Requests.create_in_transaction(attrs, %{directed: true})
      end)

    event = Repo.get_by!(Event, event: "cms.artiment_review", resource_id: request.id)

    assert {:ok, :pass} =
             GroupherServer.Jobs.CMSArtimentReview.perform(%Oban.Job{
               args: %{"event_id" => event.id},
               attempt: 1,
               max_attempts: 3
             })

    assert %{status: :failed, last_error_code: "7503", locked_by: nil, failure_generation: 1} =
             Repo.get!(Event, event.id)

    assert %{state: :queued, payload: payload} = Repo.get!(ArtimentReview, request.id)
    assert payload["images"] == [%{"asset_id" => -1, "immutable_version" => "sha256:missing"}]
    Repo.delete_all(from(j in Oban.Job, where: j.args["event_id"] == ^event.id))
    persisted = Repo.get!(ArtimentReview, request.id)
    running = Repo.update!(Ecto.Changeset.change(persisted, state: :running))
    assert {:error, :review_request_not_recoverable} = recover(ctx, event)
    refute Repo.exists?(from(r in Retry, where: r.event_id == ^event.id))
    Repo.update!(Ecto.Changeset.change(running, state: :queued))
    assert {:ok, %{outcome: :requeued}} = recover(ctx, event)
    assert %{status: :waiting, operation_ref: ref} = Repo.get!(Event, event.id)
    assert ref == request.operation_ref
  end

  test "a current request with retained payload can recover its original effect", ctx do
    {request, event} = request(ctx)
    assert {:ok, %{outcome: :requeued}} = recover(ctx, event)
    assert Repo.get!(ArtimentReview, request.id) == request
    current = Repo.get!(Event, event.id)
    assert current.status == :waiting
    assert current.operation_ref == request.operation_ref
    assert current.dedupe_key == event.dedupe_key
    assert current.data == event.data
    retry = Repo.get_by!(Retry, event_id: event.id)
    assert retry.original_operation_ref == request.operation_ref
    refute retry.retry_operation_ref == request.operation_ref
  end

  test "completed opinions recover by acknowledgement without restoring private payload", ctx do
    {request, event} = request(ctx)

    request =
      Repo.update!(
        ArtimentReview.changeset(request, %{
          state: :completed,
          result: %{"status" => "clear"},
          payload: %{},
          applied_at: DateTime.utc_now(:second)
        })
      )

    assert {:ok, %{outcome: :requeued}} = recover(ctx, event)

    assert {:ok, :pass} =
             GroupherServer.Jobs.CMSArtimentReview.perform(%Oban.Job{
               args: %{"event_id" => event.id},
               attempt: 1,
               max_attempts: 8
             })

    assert Repo.get!(ArtimentReview, request.id) == request
    assert Repo.get!(Event, event.id).status == :done
  end

  test "expired, replaced, outdated, failed and empty requests cannot reset delivery or audit",
       ctx do
    now = DateTime.utc_now(:second)

    for changes <- [
          %{payload_expires_at: DateTime.add(now, -1, :second)},
          %{replaced_at: now},
          %{outdated_at: now},
          %{state: :failed, payload: %{}, result: %{"error" => "payload_expired"}},
          %{payload: %{}},
          %{state: :completed, result: nil}
        ] do
      {request, event} = request(ctx)
      Repo.update!(ArtimentReview.changeset(request, changes))
      assert_refused(ctx, event)
    end
  end

  test "a mismatched request identity or operation never becomes a new review", ctx do
    {_request, event} = request(ctx)
    original_data = event.data

    event =
      Repo.update!(
        Ecto.Changeset.change(event,
          data: Map.put(event.data, "request_id", Ecto.UUID.generate())
        )
      )

    assert_refused(ctx, event)

    event =
      Repo.update!(
        Ecto.Changeset.change(event, data: original_data, operation_ref: Ecto.UUID.generate())
      )

    assert_refused(ctx, event)
  end

  test "a deleted canonical resource is not revived by retrying its review", ctx do
    {_request, event} = request(ctx)
    life = Repo.get_by!(ArticleLifecycle, article_id: ctx.article.id)

    Repo.update!(
      Ecto.Changeset.change(life, state: :deleted, deleted_at: DateTime.utc_now(:second))
    )

    assert_refused(ctx, event)
  end

  test "missing public content or request rows fail before enqueue", ctx do
    {request, event} = request(ctx)
    Repo.delete!(Repo.get!(ArticlePublic, ctx.article.id))
    assert_refused(ctx, event)
    Repo.delete!(request)
    assert_refused(ctx, event)
  end

  defp request(ctx) do
    {:ok, request} =
      Repo.transact_result(fn ->
        CMS.Review.Requests.create_in_transaction(%{
          target_type: :article,
          article_id: ctx.article.id,
          community_id: ctx.community.id,
          operation_ref: Ecto.UUID.generate(),
          policy_snapshot: %{"review_mode" => "immediate"},
          payload: %{"text" => %{"title" => "Review", "body" => "Current public content"}}
        })
      end)

    event = Repo.get_by!(Event, event: "cms.artiment_review", resource_id: request.id)

    assert {:error, _} =
             CMS.Outbox.execute(event.id, fn _ -> {:error, :temporary_review_failure} end,
               on_error: :fail
             )

    {request, Repo.get!(Event, event.id)}
  end

  defp assert_refused(ctx, event) do
    requests = Repo.all(ArtimentReview) |> Enum.sort_by(& &1.id)
    jobs = Repo.all(Oban.Job)
    retries = Repo.all(Retry)
    assert {:error, :review_request_not_recoverable} = recover(ctx, event)
    assert Repo.get!(Event, event.id) == event
    assert Repo.all(ArtimentReview) |> Enum.sort_by(& &1.id) == requests
    assert Repo.all(Oban.Job) == jobs
    assert Repo.all(Retry) == retries
  end

  defp recover(ctx, event) do
    previous = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      CMS.retry_outbox_event(event.id, 1, ctx.root, "review delivery recovered")
    after
      Application.put_env(:groupher_server, :env, previous)
    end
  end
end
