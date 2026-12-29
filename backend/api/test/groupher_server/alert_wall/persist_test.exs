defmodule GroupherServer.Test.AlertWall.PersistTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{AlertWall, CMS, Passport, Repo}
  alias CMS.Model.{ArtimentReview, CommandReceipt, CommunityAdmin}
  alias Passport.Model.GlobalPassport
  alias AlertWall.Model.{Action, Item, UserReport}

  test "add is idempotent and a fresh AI source replaces the opinion as one unit" do
    first_ref = Ecto.UUID.generate()
    second_ref = Ecto.UUID.generate()
    first_source = Ecto.UUID.generate()
    second_source = Ecto.UUID.generate()

    first_attrs =
      item_attrs(
        first_source,
        [%{"type" => "spam", "evidence" => "link", "explanation" => "promotion"}],
        "suspect"
      )

    assert {:ok, {:ok, first}} =
             Repo.transaction(fn -> AlertWall.add_in_transaction(first_attrs, first_ref) end)

    assert {:ok, {:ok, replay}} =
             Repo.transaction(fn -> AlertWall.add_in_transaction(first_attrs, first_ref) end)

    assert replay.id == first.id

    second_attrs = item_attrs(second_source, [], "clear")

    assert {:ok, {:ok, current}} =
             Repo.transaction(fn -> AlertWall.add_in_transaction(second_attrs, second_ref) end)

    assert current.id == first.id
    assert current.ai_source_ref == second_source
    assert current.sus_notes == []
    assert current.summary == "clear"
  end

  test "replaying an add with different intent is rejected" do
    operation_ref = Ecto.UUID.generate()
    attrs = item_attrs(nil, [], "report-only")

    assert {:ok, {:ok, _item}} =
             Repo.transaction(fn -> AlertWall.add_in_transaction(attrs, operation_ref) end)

    assert {:ok, {:error, %{reason: :operation_conflict}}} =
             Repo.transaction(fn ->
               AlertWall.add_in_transaction(%{attrs | summary: "different"}, operation_ref)
             end)
  end

  test "report creation is idempotent and withdrawal updates every linked item projection" do
    {:ok, reporter} = db_insert(:user)
    operation_ref = Ecto.UUID.generate()
    attrs = report_attrs(reporter.id)

    assert {:ok, {:ok, report}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(attrs, operation_ref)
             end)

    assert {:ok, {:ok, replay}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(attrs, operation_ref)
             end)

    assert replay.id == report.id
    assert AlertWall.count_active_item_reports(report.item_id) == 1

    assert {:ok, {:ok, %{report: withdrawn, item_ids: [item_id]}}} =
             Repo.transaction(fn ->
               AlertWall.withdraw_report_in_transaction(report.id, reporter.id)
             end)

    assert withdrawn.withdrawn_at
    assert item_id == report.item_id
    assert AlertWall.count_active_item_reports(item_id) == 0
  end

  test "report threshold counts distinct reporters within one observed version" do
    {:ok, first_reporter} = db_insert(:user)
    {:ok, second_reporter} = db_insert(:user)
    {:ok, third_reporter} = db_insert(:user)

    submit = fn reporter, version ->
      attrs = %{report_attrs(reporter.id) | observed_version: version}

      assert {:ok, {:ok, report}} =
               Repo.transaction(fn ->
                 AlertWall.submit_report_in_transaction(attrs, Ecto.UUID.generate())
               end)

      report
    end

    first = submit.(first_reporter, 1)
    same_version = submit.(second_reporter, 1)
    new_version = submit.(third_reporter, 2)

    assert first.item_id == same_version.item_id
    assert first.item_id == new_version.item_id
    assert AlertWall.Persist.active_reporter_count(first.item_id, 1) == 2
    assert AlertWall.Persist.active_reporter_count(first.item_id, 2) == 1
  end

  test "Comment report keeps reporting Community separate from platform decision scope" do
    {:ok, reporter} = db_insert(:user)
    {:ok, reporting_community} = db_insert(:community)

    attrs =
      report_attrs(reporter.id)
      |> Map.merge(%{
        target_type: :comment,
        target_id: "987654",
        community_id: nil,
        reported_in_community_id: reporting_community.id
      })

    assert {:ok, {:ok, report}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(attrs, Ecto.UUID.generate())
             end)

    assert report.community_id == reporting_community.id
    assert is_nil(Repo.get!(Item, report.item_id).community_id)
  end

  test "a cross Community Comment report promotes the origin queue to platform" do
    {:ok, origin_reporter} = db_insert(:user)
    {:ok, mirror_reporter} = db_insert(:user)
    {:ok, origin} = db_insert(:community)
    {:ok, mirror} = db_insert(:community)

    origin_attrs =
      report_attrs(origin_reporter.id)
      |> Map.merge(%{
        target_type: :comment,
        target_id: "876543",
        community_id: origin.id,
        reported_in_community_id: origin.id
      })

    assert {:ok, {:ok, first}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(origin_attrs, Ecto.UUID.generate())
             end)

    mirror_attrs =
      %{origin_attrs | reporter_id: mirror_reporter.id, community_id: nil}
      |> Map.put(:reported_in_community_id, mirror.id)

    assert {:ok, {:ok, second}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(mirror_attrs, Ecto.UUID.generate())
             end)

    assert first.item_id == second.item_id
    assert Repo.get!(Item, first.item_id).community_id == nil
    assert Repo.get!(UserReport, first.id).community_id == origin.id
    assert second.community_id == mirror.id
  end

  test "report CommandPipeline accepts the canonical AlertWall target and stores its Receipt" do
    {_community, article, _attrs, _author} = mock_article(:post)
    {:ok, reporter} = db_insert(:user)
    command_id = Ecto.UUID.generate()
    public = Repo.get!(GroupherServer.CMS.Model.ArticlePublic, article.id)
    version = GroupherServer.CMS.Review.SnapshotVersion.from_id(public.snapshot_id)

    assert {:ok, report} =
             AlertWall.submit_report(
               %{
                 owner: :cms,
                 target_type: :article,
                 target_id: article.id,
                 observed_version: version,
                 community_id: nil
               },
               :spam,
               "Please review",
               reporter,
               command_id
             )

    assert report.reporter_id == reporter.id
    assert report.target_id == article.id
    assert report.observed_version == version

    {:ok, target_user} = db_insert(:user)

    assert {:ok, account_report} =
             AlertWall.submit_report(
               %{
                 owner: :accounts,
                 target_type: :user,
                 target_id: Integer.to_string(target_user.id),
                 community_id: nil
               },
               :impersonation,
               "This account is impersonating another person",
               reporter,
               Ecto.UUID.generate()
             )

    assert account_report.owner == :accounts
    assert account_report.target_type == :user

    for target_id <- ["999999999", Integer.to_string(reporter.id), "invalid"] do
      invalid_command_id = Ecto.UUID.generate()

      assert {:error, _} =
               AlertWall.submit_report(
                 %{owner: :accounts, target_type: :user, target_id: target_id},
                 :spam,
                 "Invalid target",
                 reporter,
                 invalid_command_id
               )

      refute Repo.get_by(CommandReceipt, command_id: invalid_command_id)
      refute Repo.get_by(UserReport, reporter_id: reporter.id, target_id: target_id)
    end
  end

  test "a report records its observed version without locking current content" do
    {_community, article, _attrs, _author} = mock_article(:post)
    {:ok, reporter} = db_insert(:user)

    assert {:ok, report} =
             AlertWall.submit_report(
               %{
                 owner: :cms,
                 target_type: :article,
                 target_id: article.id,
                 observed_version: 2,
                 community_id: nil
               },
               :spam,
               "I saw version 2",
               reporter,
               Ecto.UUID.generate()
             )

    assert report.observed_version == 2
    assert Repo.get!(Item, report.item_id).target_id == article.id
  end

  test "only a reviewer in the item's scope can read report details" do
    {community, article, _attrs, _author} = mock_article(:post)
    {:ok, reporter} = db_insert(:user)
    {:ok, reviewer} = db_insert(:user)

    reviewer = grant_community_permissions(community, reviewer, %{"review.read" => true})
    {:ok, legacy_user} = db_insert(:user)

    legacy_reviewer =
      Map.put(legacy_user, :cur_passport, %{
        community.slug => %{"cms" => %{"review.read" => true}}
      })

    assert {:ok, {:ok, report}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(
                 %{
                   reporter_id: reporter.id,
                   owner: :cms,
                   target_type: :article,
                   target_id: article.id,
                   observed_version: 1,
                   community_id: community.id,
                   report_type: "SPAM",
                   details: "A promotion link"
                 },
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, %{entries: [visible]}} = AlertWall.page_item_reports(report.item_id, reviewer)
    assert visible.details == "A promotion link"
    assert {:error, _reason} = AlertWall.page_item_reports(report.item_id, reporter)
    assert {:error, _reason} = AlertWall.page_item_reports(report.item_id, legacy_reviewer)

    assert {:ok, %{entries: wall_items}} =
             AlertWall.page_items(%{type: :community, community: community}, nil, reviewer)

    assert Enum.any?(wall_items, &(&1.id == report.item_id))

    assert {:error, _reason} =
             AlertWall.page_items(%{type: :community, community: community}, nil, legacy_reviewer)
  end

  test "resolve CommandPipeline returns GraphQL fields and rejects a stale item version" do
    {:ok, reviewer} = db_insert(:user)
    reviewer = grant_global_permissions(reviewer, %{"review.platform.decide" => true})
    command_id = Ecto.UUID.generate()

    assert {:ok, {:ok, item}} =
             Repo.transaction(fn ->
               AlertWall.add_in_transaction(
                 item_attrs(nil, [], "needs review"),
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, %{item_id: item_id, resolution: "reviewed"}} =
             AlertWall.resolve_item(item.id, "reviewed", item.version, reviewer, command_id)

    assert item_id == item.id
    receipt = Repo.get_by!(CommandReceipt, command_id: command_id)

    assert Repo.get_by!(Action, item_id: item.id, action: :resolve).operation_ref ==
             receipt.operation_ref

    assert {:error, _reason} =
             AlertWall.resolve_item(
               item.id,
               "reviewed again",
               item.version,
               reviewer,
               Ecto.UUID.generate()
             )
  end

  test "community Wall resolution reads Community Passport facts from storage" do
    {community, article, _attrs, _author} = mock_article(:post)
    {:ok, reviewer} = db_insert(:user)
    reviewer = grant_community_permissions(community, reviewer, %{"review.decide" => true})

    assert {:ok, {:ok, item}} =
             Repo.transaction(fn ->
               AlertWall.add_in_transaction(
                 %{
                   owner: :cms,
                   target_type: :article,
                   target_id: article.id,
                   community_id: community.id,
                   ai_source_ref: Ecto.UUID.generate(),
                   sus_notes: [],
                   summary: "community review"
                 },
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, %{item_id: item_id, resolution: "reviewed"}} =
             AlertWall.resolve_item(
               item.id,
               "reviewed",
               item.version,
               reviewer,
               Ecto.UUID.generate()
             )

    assert item_id == item.id

    {:ok, legacy_reviewer} = db_insert(:user)

    legacy_reviewer =
      Map.put(legacy_reviewer, :cur_passport, %{
        community.slug => %{"cms" => %{"review.decide" => true}}
      })

    assert {:ok, {:ok, pending_item}} =
             Repo.transaction(fn ->
               AlertWall.add_in_transaction(
                 %{
                   owner: :cms,
                   target_type: :article,
                   target_id: article.id,
                   community_id: community.id,
                   ai_source_ref: Ecto.UUID.generate(),
                   sus_notes: [],
                   summary: "legacy passport must not grant access"
                 },
                 Ecto.UUID.generate()
               )
             end)

    assert {:error, _reason} =
             AlertWall.resolve_item(
               pending_item.id,
               "reviewed",
               pending_item.version,
               legacy_reviewer,
               Ecto.UUID.generate()
             )
  end

  test "old reports become outdated while reports on current content can be resolved" do
    {:ok, reporter} = db_insert(:user)
    first_attrs = report_attrs(reporter.id)
    first_operation = Ecto.UUID.generate()

    assert {:ok, {:ok, old_report}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(first_attrs, first_operation)
             end)

    assert {:ok, {:ok, _item}} =
             Repo.transaction(fn ->
               AlertWall.supersede_in_transaction(
                 old_report.item_id,
                 Ecto.UUID.generate(),
                 :cms
               )
             end)

    outdated = Repo.get!(UserReport, old_report.id)
    assert outdated.outdated_at
    assert AlertWall.count_active_item_reports(old_report.item_id) == 0
    assert AlertWall.count_item_reports(old_report.item_id) == 1
    assert is_nil(outdated.resolved_at)
    assert AlertWall.count_active_item_reports(old_report.item_id) == 0

    current_attrs = report_attrs(reporter.id)

    assert {:ok, {:ok, current_report}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(current_attrs, Ecto.UUID.generate())
             end)

    assert {:ok, {:ok, _item}} =
             Repo.transaction(fn ->
               AlertWall.resolve_in_transaction(
                 current_report.item_id,
                 "reviewed",
                 Ecto.UUID.generate(),
                 nil
               )
             end)

    resolved = Repo.get!(UserReport, current_report.id)
    assert resolved.resolved_at
    assert resolved.resolution == "reviewed"
    assert is_nil(resolved.outdated_at)
  end

  test "hasReports follows active report status and excludes resolved reports" do
    {:ok, reviewer} = db_insert(:user)
    {:ok, reporter} = db_insert(:user)
    reviewer = grant_global_permissions(reviewer, %{"review.platform.read" => true})
    attrs = Map.put(item_attrs(nil, [], "resolved report only"), :target_id, Ecto.UUID.generate())

    assert {:ok, {:ok, item}} =
             Repo.transaction(fn -> AlertWall.add_in_transaction(attrs, Ecto.UUID.generate()) end)

    assert {:ok, {:ok, report}} =
             Repo.transaction(fn ->
               AlertWall.submit_report_in_transaction(
                 Map.put(report_attrs(reporter.id), :target_id, item.target_id),
                 Ecto.UUID.generate()
               )
             end)

    assert report.item_id == item.id

    assert {:ok, %{entries: active}} =
             AlertWall.page_items(%{type: :platform}, %{has_reports: true}, reviewer)

    assert Enum.any?(active, &(&1.id == item.id))

    report
    |> UserReport.changeset(%{resolved_at: DateTime.utc_now(:second), resolution: "reviewed"})
    |> Repo.update!()

    assert {:ok, %{entries: active}} =
             AlertWall.page_items(%{type: :platform}, %{has_reports: true}, reviewer)

    refute Enum.any?(active, &(&1.id == item.id))
  end

  test "closed Wall items remain available in the review history" do
    {:ok, reviewer} = db_insert(:user)
    reviewer = grant_global_permissions(reviewer, %{"review.platform.read" => true})

    assert {:ok, {:ok, item}} =
             Repo.transaction(fn ->
               AlertWall.add_in_transaction(
                 Map.put(item_attrs(nil, [], "earlier report"), :target_id, Ecto.UUID.generate()),
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, {:ok, _item}} =
             Repo.transaction(fn ->
               AlertWall.supersede_in_transaction(item.id, Ecto.UUID.generate(), :cms)
             end)

    assert {:ok, %{entries: open}} = AlertWall.page_items(%{type: :platform}, nil, reviewer)
    refute Enum.any?(open, &(&1.id == item.id))

    assert {:ok, %{entries: history}} =
             AlertWall.page_items(%{type: :platform}, %{closed: true}, reviewer)

    assert %{status: :superseded} = Enum.find(history, &(&1.id == item.id))
  end

  test "account target deletion supersedes open account-owned items" do
    attrs = %{
      owner: :accounts,
      target_type: :user,
      target_id: "108965",
      community_id: nil,
      ai_source_ref: nil,
      sus_notes: [],
      summary: "impersonation"
    }

    assert {:ok, {:ok, item}} =
             Repo.transaction(fn -> AlertWall.add_in_transaction(attrs, Ecto.UUID.generate()) end)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               AlertWall.mark_account_target_deleted_in_transaction(
                 :user,
                 "108965",
                 Ecto.UUID.generate()
               )
             end)

    assert Repo.get!(Item, item.id).status == :superseded
  end

  test "Article changes supersede migrated Doc Wall identities" do
    article_id = Ecto.UUID.generate()
    legacy_doc_target_id = "#{article_id}:42"

    assert {:ok, {:ok, item}} =
             Repo.transaction(fn ->
               AlertWall.add_in_transaction(
                 item_attrs(nil, [], "migrated Doc report")
                 |> Map.put(:target_id, legacy_doc_target_id),
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               AlertWall.mark_content_changed_in_transaction(
                 :article,
                 article_id,
                 Ecto.UUID.generate()
               )
             end)

    assert Repo.get!(Item, item.id).status == :superseded
  end

  test "AI Wall transitions stay inside the review request community scope" do
    {community_a, article, _attrs, _author} = mock_article(:post)
    {:ok, community_b} = db_insert(:community)

    current_requests =
      Repo.all(
        from(request in ArtimentReview,
          where: request.article_id == ^article.id and is_nil(request.outdated_at)
        )
      )

    system_request = Enum.find(current_requests, &is_nil(&1.community_id))
    community_a_request = Enum.find(current_requests, &(&1.community_id == community_a.id))
    assert %ArtimentReview{} = system_request
    assert %ArtimentReview{} = community_a_request
    community_b_request = review_request(article.id, community_b.id)

    system_item = review_item(article.id, nil, system_request.id)

    community_a_item =
      review_item(article.id, community_a.id, community_a_request.id)

    community_b_item =
      review_item(article.id, community_b.id, community_b_request.id)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               AlertWall.mark_content_changed_in_transaction(
                 :article,
                 article.id,
                 Ecto.UUID.generate()
               )
             end)

    assert Repo.get!(Item, system_item.id).status == :superseded
    assert Repo.get!(Item, community_a_item.id).status == :superseded
    assert Repo.get!(Item, community_b_item.id).status == :superseded

    community_a_item = review_item(article.id, community_a.id, community_a_request.id)
    community_b_item = review_item(article.id, community_b.id, community_b_request.id)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               AlertWall.resolve_target_in_transaction(
                 %{
                   owner: :cms,
                   target_type: :article,
                   target_id: article.id,
                   community_id: community_a.id
                 },
                 "human_cleared",
                 Ecto.UUID.generate()
               )
             end)

    assert Repo.get!(Item, community_a_item.id).status == :resolved
    assert Repo.get!(Item, community_b_item.id).status == :open
  end

  defp item_attrs(ai_source_ref, sus_notes, summary) do
    %{
      owner: :cms,
      target_type: :article,
      target_id: "stable-article",
      community_id: nil,
      ai_source_ref: ai_source_ref,
      sus_notes: sus_notes,
      summary: summary
    }
  end

  defp grant_community_permissions(community, user, permissions) do
    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      user_id: user.id,
      community_id: community.id,
      permissions: permissions
    })
    |> Repo.insert!()

    user
  end

  defp grant_global_permissions(user, permissions) do
    %GlobalPassport{}
    |> GlobalPassport.changeset(%{user_id: user.id, permissions: permissions})
    |> Repo.insert!()

    user
  end

  defp report_attrs(reporter_id) do
    %{
      reporter_id: reporter_id,
      owner: :cms,
      target_type: :article,
      target_id: "report-target",
      observed_version: 1,
      community_id: nil,
      report_type: "SPAM",
      details: "Please review"
    }
  end

  defp review_request(article_id, community_id) do
    now = DateTime.utc_now(:second)

    {:ok, request} =
      %ArtimentReview{}
      |> ArtimentReview.changeset(%{
        target_type: :article,
        operation_ref: Ecto.UUID.generate(),
        article_id: article_id,
        community_id: community_id,
        policy_snapshot: %{"scope" => if(community_id, do: "community", else: "system")},
        payload: %{"text" => %{"title" => "example", "body" => "example"}},
        state: :completed,
        payload_expires_at: DateTime.add(now, 3_600, :second),
        applied_at: now
      })
      |> Repo.insert()

    request
  end

  defp review_item(article_id, community_id, request_id) do
    attrs = %{
      owner: :cms,
      target_type: :article,
      target_id: article_id,
      community_id: community_id,
      ai_source_ref: request_id,
      sus_notes: [],
      summary: "review"
    }

    assert {:ok, {:ok, item}} =
             Repo.transaction(fn ->
               AlertWall.add_in_transaction(attrs, Ecto.UUID.generate())
             end)

    item
  end
end
