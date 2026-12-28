defmodule PostUpvoteAudit.Notices do
  import Ecto.Query

  alias GroupherServer.{CMS, Messaging, Repo}
  alias CMS.Interactions.Model.NoticeOrigin
  alias CMS.Model.BindingInstance

  def verify(article, community_id, author, added, removed) do
    with {:ok, publish} <- publication(article, community_id),
         :ok <- verify_publication(publish, article, community_id),
         :ok <- verify_vote(article, community_id, author, added, removed) do
      verify_no_legacy_delivery(article, publish, added, removed)
    end
  end

  defp verify_no_legacy_delivery(article, publish, added, removed) do
    keys =
      Enum.map([added, removed] -- [nil], &"interaction:#{&1.id}:notification") ++
        Enum.map(
          publish.data["notify_user_ids"],
          &"article-first-publication:#{publish.id}:#{&1}"
        )

    legacy_notices? =
      Repo.exists?(from(n in Messaging.Model.Notice, where: n.article_id == ^article))

    legacy_claims? =
      Repo.exists?(from(d in Messaging.Notices.Dedup, where: d.delivery_key in ^keys))

    if legacy_notices? or legacy_claims?, do: {:error, :legacy_notice_present}, else: :ok
  end

  defp publication(article, community_id) do
    rows =
      Repo.all(
        from(e in CMS.Outbox.Event,
          where:
            e.event == "article.first_published_notification" and e.resource_type == "article" and
              e.resource_id == ^article
        )
      )

    case rows do
      [%{status: :done, data: %{"community_id" => ^community_id}} = event] -> {:ok, event}
      [%{status: status}] when status in [:waiting, :running, :retrying] -> :pending
      _ -> {:error, :unexpected_publication_source}
    end
  end

  defp verify_publication(event, article, community_id) do
    %{
      "occurrence_ref" => ref,
      "notify_user_ids" => audience,
      "author" => %{"id" => actor},
      "binding_instance_id" => binding,
      "occurred_at" => occurred_at
    } = event.data

    operation = event.operation_ref

    snapshot =
      Repo.one(
        from(s in "publication_snapshots",
          where: s.event_id == type(^event.id, Ecto.UUID),
          select:
            {s.occurrence_ref, type(s.article_id, Ecto.UUID), s.community_id, s.author_id,
             type(s.operation_ref, Ecto.UUID), s.binding_instance_id, s.occurred_at}
        ),
        prefix: "messaging"
      )

    recipients =
      Repo.all(
        from(r in "publication_recipients",
          where: r.event_id == type(^event.id, Ecto.UUID),
          select: {r.recipient_id, r.scope_type, r.community_id, r.occurrence_ref}
        ),
        prefix: "messaging"
      )

    expected = Enum.sort(audience)
    facts = member_rows("publication", ref)

    with {^ref, ^article, ^community_id, ^actor, ^operation, ^binding, stored_time} <- snapshot,
         {:ok, time, _} <- DateTime.from_iso8601(occurred_at),
         :eq <- DateTime.compare(stored_time, time),
         true <- expected == Enum.sort(Enum.map(recipients, &elem(&1, 0))),
         true <- Enum.all?(recipients, &match?({_, "community", ^community_id, ^ref}, &1)),
         true <- expected == Enum.sort(Enum.map(facts, & &1.recipient_id)),
         true <- Enum.all?(facts, &publication_member?(&1, actor, community_id)) do
      verify_readback(facts, true)
    else
      _ -> {:error, :unexpected_publication_notice}
    end
  end

  defp publication_member?(row, actor, community_id) do
    match?(
      %{
        shape: "single",
        scope_type: "community",
        scope_ref: ^community_id,
        stream: "notification",
        actor_id: ^actor
      },
      row
    ) and active?(row)
  end

  defp verify_vote(article, community_id, author, added, removed) do
    rows = member_rows("interaction", added.fact_ref)
    removal_id = if removed, do: removed.id

    binding = added.binding_ref

    with %NoticeOrigin{type: :upvote, target_type: :article, scope_type: :binding} = origin <-
           Repo.get(NoticeOrigin, added.fact_ref),
         true <- origin.event_id == added.id and origin.remove_event_id == removal_id,
         true <-
           is_nil(removed) or
             (removed.fact_ref == added.fact_ref and origin.removed_at == removed.occurred_at),
         true <- origin.recipient_id == author and origin.actor_id == added.identity_ref,
         true <- origin.article_ref == article and origin.community_id == community_id,
         true <-
           origin.operation_ref == added.operation_ref and origin.occurred_at == added.occurred_at,
         true <- origin.binding_ref == binding and is_nil(origin.erased_at),
         %BindingInstance{
           article_id: ^article,
           community_id: ^community_id,
           physical_binding_id: ^binding,
           closed_at: nil
         } <-
           Repo.get(BindingInstance, origin.scope_ref),
         [row] <- rows,
         true <- vote_member?(row, origin, article),
         true <-
           if(removed,
             do: retired?(row, origin),
             else: active?(row) and is_nil(origin.removed_at)
           ),
         [message_id] <- article_vote_groups(article),
         true <- message_id == row.message_id do
      with :ok <- verify_readback([row], is_nil(removed)) do
        verify_readback([%{row | recipient_id: added.identity_ref}], false)
      end
    else
      _ -> {:error, :invalid_author_notification}
    end
  end

  defp vote_member?(row, origin, article) do
    row.recipient_id == origin.recipient_id and row.actor_id == origin.actor_id and
      row.scope_type == "binding" and row.scope_ref == origin.scope_ref and
      row.shape == "group" and row.stream == "notification" and row.group_type == "upvote" and
      row.target_type == "article" and row.target_ref == article
  end

  defp active?(row) do
    row.active == true and row.visible == true and row.message_visible == true and
      is_nil(row.withdrawn_at) and is_nil(row.member_withdrawn_at)
  end

  defp retired?(row, origin) do
    not is_nil(origin.removed_at) and not is_nil(row.withdrawn_at) and
      not is_nil(row.member_withdrawn_at) and row.active == false and row.visible == false and
      row.message_visible == false and row.unread == false and not is_nil(row.closed_at)
  end

  defp verify_readback(rows, visible) do
    unavailable = Messaging.ErrorCat.inbox_unavailable()

    Enum.reduce_while(rows, :ok, fn row, :ok ->
      case Messaging.inbox_detail(row.recipient_id, to_string(row.message_id)) do
        {:ok, %{id: id, actor_count: 1, title: title, url: url}}
        when visible and id == row.message_id and is_binary(title) and is_binary(url) ->
          {:cont, :ok}

        {:error, ^unavailable} when not visible ->
          {:cont, :ok}

        _ ->
          {:halt, {:error, :invalid_recipient_readback}}
      end
    end)
  end

  defp member_rows(type, ref) do
    Repo.all(
      from(n in "notice_facts",
        left_join: member in "message_members",
        on: member.notice_id == n.id,
        left_join: message in "messages",
        on: message.id == member.message_id,
        where: n.occurrence_type == ^type and n.occurrence_ref == ^ref,
        select: %{
          recipient_id: n.recipient_id,
          scope_type: n.scope_type,
          scope_ref: n.scope_ref,
          withdrawn_at: n.withdrawn_at,
          member_withdrawn_at: member.withdrawn_at,
          actor_id: member.actor_id,
          active: member.active,
          visible: member.visible,
          message_id: message.id,
          message_visible: message.visible,
          closed_at: message.closed_at,
          unread: message.unread,
          shape: message.shape,
          stream: message.stream,
          group_type: message.group_type,
          target_type: message.target_type,
          target_ref: message.target_ref
        }
      ),
      prefix: "messaging"
    )
  end

  defp article_vote_groups(article) do
    Repo.all(
      from(m in "messages",
        where:
          m.group_type == "upvote" and m.target_type == "article" and m.target_ref == ^article,
        select: m.id
      ),
      prefix: "messaging"
    )
  end
end
