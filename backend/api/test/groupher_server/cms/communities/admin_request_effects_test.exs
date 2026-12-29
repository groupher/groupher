defmodule GroupherServer.Test.CMS.Communities.AdminRequestEffectsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.CMS
  alias CMS.Communities.Admins.Effects
  alias CMS.Model.CommunityAdminRequest
  alias CMS.Outbox.Event

  test "recipient intents deduplicate and roll back with the domain transaction" do
    {:ok, actor} = db_insert(:user)
    {:ok, recipient} = db_insert(:user)
    {:ok, community} = mock_community(actor)

    request = insert_request(community, recipient, actor, :invite, recipient)

    operation = Ecto.UUID.generate()

    assert {:error, :failed_later} =
             Repo.transaction(fn ->
               assert {:ok, [_]} =
                        Effects.request_notice(
                          community,
                          request,
                          :created,
                          actor,
                          [recipient.id],
                          operation
                        )

               Repo.rollback(:failed_later)
             end)

    refute Repo.exists?(from(e in Event, where: e.operation_ref == ^operation))

    assert {:ok, :pass} =
             Repo.transaction(fn ->
               assert {:ok, [_]} =
                        Effects.request_notice(
                          community,
                          request,
                          :created,
                          actor,
                          [recipient.id, recipient.id],
                          operation
                        )

               assert {:ok, [_]} =
                        Effects.request_notice(
                          community,
                          request,
                          :created,
                          actor,
                          [recipient.id],
                          operation
                        )

               :pass
             end)

    assert Repo.aggregate(from(e in Event, where: e.operation_ref == ^operation), :count) == 1

    event = Repo.one!(from(e in Event, where: e.operation_ref == ^operation))
    assert event.data["request_id"] == request.id
    assert event.data["recipient_id"] == recipient.id

    assert {:ok, :pass} =
             GroupherServer.Jobs.CMSOutboxAdminRequest.perform(%Oban.Job{
               args: %{"event_id" => event.id}
             })

    assert Repo.get!(Event, event.id).status == :done

    assert_request_fact(request, :created, :invite, recipient.id, actor.id)

    assert {:ok, :pass} =
             GroupherServer.Jobs.CMSOutboxAdminRequest.perform(%Oban.Job{
               args: %{"event_id" => event.id}
             })

    assert_request_fact(request, :created, :invite, recipient.id, actor.id)
  end

  test "application and result requests deliver their declared action and actor" do
    {:ok, actor} = db_insert(:user)
    {:ok, recipient} = db_insert(:user)
    {:ok, community} = mock_community(actor)

    request = insert_request(community, actor, actor, :apply, recipient)

    operation = Ecto.UUID.generate()

    assert {:ok, :pass} =
             Repo.transaction(fn ->
               assert {:ok, [_]} =
                        Effects.request_notice(
                          community,
                          request,
                          :created,
                          actor,
                          [recipient.id],
                          operation
                        )

               :pass
             end)

    event = Repo.one!(from(e in Event, where: e.operation_ref == ^operation))

    assert {:ok, :pass} =
             GroupherServer.Jobs.CMSOutboxAdminRequest.perform(%Oban.Job{
               args: %{"event_id" => event.id}
             })

    assert_request_fact(request, :created, :apply, recipient.id, actor.id)

    result_request = %{request | revision: 2}
    result_operation = Ecto.UUID.generate()

    assert {:ok, :pass} =
             Repo.transaction(fn ->
               assert {:ok, [_]} =
                        Effects.request_notice(
                          community,
                          result_request,
                          :decided,
                          actor,
                          [recipient.id],
                          result_operation
                        )

               :pass
             end)

    result_event = Repo.one!(from(e in Event, where: e.operation_ref == ^result_operation))

    assert {:ok, :pass} =
             GroupherServer.Jobs.CMSOutboxAdminRequest.perform(%Oban.Job{
               args: %{"event_id" => result_event.id}
             })

    assert_request_fact(result_request, :decided, :result, recipient.id, actor.id)
  end

  test "system expiry result permits an empty actor snapshot" do
    {:ok, actor} = db_insert(:user)
    {:ok, recipient} = db_insert(:user)
    {:ok, community} = mock_community(actor)

    request = insert_request(community, recipient, actor, :invite, recipient)
    request = Repo.update!(Ecto.Changeset.change(request, status: :expired, revision: 2))

    operation = Ecto.UUID.generate()

    assert {:ok, :pass} =
             Repo.transaction(fn ->
               assert {:ok, [_]} =
                        Effects.request_notice(
                          community,
                          request,
                          :expired,
                          :system,
                          [recipient.id],
                          operation
                        )

               :pass
             end)

    event = Repo.one!(from(e in Event, where: e.operation_ref == ^operation))

    assert {:ok, :pass} =
             GroupherServer.Jobs.CMSOutboxAdminRequest.perform(%Oban.Job{
               args: %{"event_id" => event.id}
             })

    assert_request_fact(request, :expired, :result, recipient.id, nil)
  end

  defp assert_request_fact(request, event, action, recipient, actor) do
    occurrence = "community_admin:#{request.id}:#{request.revision}:#{event}"
    reason = "#{occurrence}:#{action}"
    community_id = request.community_id

    assert %{recipient: ^recipient, actor: ^actor, reason: ^reason} =
             Repo.one!(
               from(n in "notice_facts",
                 join: m in "message_members",
                 on: m.notice_id == n.id,
                 join: r in "notice_reasons",
                 on: r.notice_id == n.id and r.type == "request",
                 where:
                   n.occurrence_type == "request" and n.occurrence_ref == ^occurrence and
                     n.scope_type == "community" and n.scope_ref == ^community_id,
                 select: %{recipient: n.recipient_id, actor: m.actor_id, reason: r.instance_ref}
               ),
               prefix: "messaging"
             )
  end

  defp insert_request(community, subject, creator, type, recipient) do
    %CommunityAdminRequest{}
    |> CommunityAdminRequest.changeset(%{
      community_id: community.id,
      subject_user_id: subject.id,
      created_by_id: creator.id,
      type: type,
      proposed_permissions: %{},
      original_recipient_ids: [recipient.id],
      expires_at: DateTime.add(DateTime.utc_now(:second), 600)
    })
    |> Repo.insert!()
  end
end
