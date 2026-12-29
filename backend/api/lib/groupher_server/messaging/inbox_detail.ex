defmodule GroupherServer.Messaging.InboxDetail do
  @moduledoc """
  在本人和展示行锁内重读原事实，按当前授权返回单条站内详情。

      展示 ID -> 当前成员 -> 授权与版本证明 -> 公开摘要 -> 复验版本

  按组内代次分批核验，每批最多 500 项。整个读取持有同一组锁，合并社区版本证明。
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User

  alias Messaging.{
    ErrorCat,
    NotificationAccess,
    NotificationAuthority,
    NotificationRequest,
    NotificationSnapshot
  }

  @prefix "messaging"
  @limit 500

  @doc "只接受列表返回的十进制展示 ID，不能用事实或业务对象 ID 代替。"
  def read(recipient, raw)
      when is_integer(recipient) and recipient > 0 and is_binary(raw) and byte_size(raw) <= 19 do
    with {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 <- Integer.parse(raw),
         true <- Integer.to_string(id) == raw,
         {:ok, detail} <- Repo.transact_result(fn -> load(recipient, id) end) do
      {:ok, detail}
    else
      _ -> unavailable()
    end
  end

  def read(_, _), do: unavailable()

  defp load(recipient, id) do
    authorize = NotificationAccess.scoped_authorizer(recipient)

    with %User{} = viewer <-
           Repo.one(from(u in User, where: u.id == ^recipient, lock: "FOR NO KEY UPDATE")),
         %{id: ^id} = message <- display(recipient, id),
         {:ok, %{latest: latest} = state} when not is_nil(latest) <-
           scan(message, recipient, authorize, nil, %{
             actors: MapSet.new(),
             latest: nil,
             unread: false,
             revision: nil,
             versions: %{}
           }),
         {:ok, detail} <- present(viewer, message, state),
         {:ok, :current} <- NotificationAuthority.validate(authorize, state.versions) do
      {:ok, detail}
    else
      _ -> unavailable()
    end
  end

  defp display(recipient, id) do
    query =
      from(m in "messages",
        where: m.recipient_id == ^recipient and m.id == ^id and m.visible,
        lock: "FOR NO KEY UPDATE",
        select: map(m, [:id, :shape, :group_type, :read_at, :read_through, :unread])
      )

    Repo.one(query, prefix: @prefix)
  end

  defp scan(message, recipient, authorize, before, state) do
    case members(recipient, message, before) do
      [] -> {:ok, state}
      rows -> scan_batch(message, recipient, authorize, rows, state)
    end
  end

  defp scan_batch(message, recipient, authorize, rows, state) do
    with {:ok, revision, visible, proof} <-
           NotificationAuthority.capture(authorize, Enum.map(rows, & &1.notice_id)),
         true <- state.revision in [nil, revision],
         {:ok, versions} <- NotificationAuthority.merge_all(state.versions, proof) do
      state =
        Enum.reduce(rows, %{state | revision: revision, versions: versions}, fn row, acc ->
          if MapSet.member?(visible, row.notice_id), do: accumulate(acc, message, row), else: acc
        end)

      if length(rows) == @limit do
        scan(message, recipient, authorize, List.last(rows).generation, state)
      else
        {:ok, state}
      end
    else
      _ -> unavailable()
    end
  end

  defp members(recipient, message, before) do
    query =
      from(m in "message_members",
        join: n in "notice_facts",
        on: n.id == m.notice_id and n.recipient_id == m.recipient_id,
        where:
          m.recipient_id == ^recipient and m.message_id == ^message.id and m.active and
            is_nil(n.withdrawn_at),
        limit: @limit,
        select: %{
          member_id: m.id,
          notice_id: n.id,
          actor_id: m.actor_id,
          generation: m.generation,
          time: m.occurred_at,
          fact_time: n.occurred_at,
          source: n.occurrence_type,
          ref: n.occurrence_ref,
          scope: n.scope_ref,
          scope_type: n.scope_type
        }
      )

    query =
      case {message.shape, before} do
        {"group", nil} ->
          from(m in query, where: not is_nil(m.generation), order_by: [desc: m.generation])

        {"group", generation} ->
          from(m in query, where: m.generation < ^generation, order_by: [desc: m.generation])

        {"single", nil} ->
          limit(query, 1)
      end

    Repo.all(query, prefix: @prefix)
  end

  defp accumulate(state, message, row) do
    unread =
      is_nil(message.read_at) and
        (message.shape == "single" or row.generation > message.read_through)

    actors =
      if row.actor_id && (unread or not message.unread),
        do: MapSet.put(state.actors, row.actor_id),
        else: state.actors

    latest =
      case state.latest do
        nil ->
          row

        previous ->
          case DateTime.compare(row.time, previous.time) do
            :gt -> row
            :eq when row.member_id > previous.member_id -> row
            _ -> previous
          end
      end

    %{state | latest: latest, unread: state.unread or unread, actors: actors}
  end

  defp present(viewer, message, %{latest: latest, unread: unread, actors: actors}) do
    with {:ok, actor} <- actor(latest.actor_id),
         {:ok, target} <- target(viewer, message.id, latest) do
      {:ok,
       Map.merge(target, %{
         id: message.id,
         activity_type: message.group_type,
         activity_at: latest.time,
         read: not unread,
         actor_count: MapSet.size(actors),
         actor: actor
       })}
    end
  end

  defp actor(nil), do: {:ok, nil}

  defp actor(id) do
    with {:ok, %{^id => user}} <- Accounts.front_desk_user_summaries([id]) do
      {:ok, Map.take(user, [:login, :nickname, :avatar])}
    else
      _ -> unavailable()
    end
  end

  defp target(viewer, _, %{source: "publication", scope_type: "binding", notice_id: id}) do
    with {:ok, %{thread: thread, community: slug, inner_id: inner, title: title}} <-
           NotificationAccess.post_location(viewer.id, id),
         true <- thread in [:post, :blog, :changelog, :doc] do
      url =
        CMS.front_desk_article_url(%{
          community_slug: slug,
          thread: thread,
          inner_id: inner,
          slug: nil
        })

      {:ok, %{title: title, url: url}}
    else
      _ -> unavailable()
    end
  end

  defp target(viewer, _, %{source: "publication", scope_type: "community", ref: ref, scope: scope}) do
    query =
      from(r in "publication_recipients",
        where:
          r.recipient_id == ^viewer.id and r.community_id == ^scope and
            r.occurrence_type == "publication" and r.occurrence_ref == ^ref,
        select: r.event_id
      )

    with {:ok, event} <- Ecto.UUID.load(Repo.one(query, prefix: @prefix)),
         {:ok, %{"article_id" => id, "title" => title}} <-
           NotificationSnapshot.publication(viewer.id, event),
         {:ok, community} <- CMS.resolve_community_ref(scope, viewer, view: :dashboard),
         {:ok, article} <- CMS.front_desk_article_lite(id, viewer, community: community),
         true <- is_integer(article.inner_id) and article.inner_id > 0 do
      url =
        CMS.front_desk_article_url(%{
          community_slug: community.slug,
          thread: article.thread,
          inner_id: article.inner_id,
          slug: article.slug
        })

      {:ok, %{title: title, url: url}}
    else
      _ -> unavailable()
    end
  end

  defp target(viewer, id, %{source: "request"}) do
    with {:ok, %{status: status}} <- NotificationRequest.detail(viewer.id, id),
         value when value in ["pending", "decided", "expired", "cancelled"] <- to_string(status) do
      {:ok, %{request_status: value}}
    else
      _ -> unavailable()
    end
  end

  defp target(viewer, _, %{source: source, notice_id: id} = fact)
       when source in ["edit", "tag"] do
    result =
      case source do
        "edit" -> NotificationAccess.edit_location(viewer.id, id)
        "tag" -> NotificationAccess.tag_location(viewer.id, id)
      end

    case result do
      {:ok, :comment} ->
        CMS.inbox_target(viewer, fact)

      {:ok, %{thread: thread, community: slug, inner_id: inner, title: title}} ->
        url = CMS.front_desk_article_url(%{community_slug: slug, thread: thread, inner_id: inner})
        {:ok, %{title: title, url: url}}

      _ ->
        unavailable()
    end
  end

  defp target(viewer, _, %{source: source} = fact)
       when source in ["comment", "ticket", "interaction"] do
    CMS.inbox_target(viewer, fact)
  end

  defp target(_, _, %{source: source}) when source in ["follow", "resource_change"] do
    {:ok, %{}}
  end

  defp target(_, _, _), do: unavailable()
  defp unavailable, do: {:error, ErrorCat.inbox_unavailable()}
end
