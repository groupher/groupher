defmodule GroupherServer.Messaging.InboxDetail do
  @moduledoc """
  在本人和展示行锁内重读原事实，按当前授权返回单条站内详情。

      展示 ID -> 当前成员 -> 授权与版本证明 -> 公开摘要 -> 复验版本

  单次最多核验 500 个成员。缺证、越界和不存在统一返回不可用。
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
         [_ | _] = rows <- members(recipient, id),
         true <- length(rows) <= @limit,
         {:ok, _, visible, versions} <-
           NotificationAuthority.capture(authorize, Enum.map(rows, & &1.notice_id)),
         [_ | _] = allowed <- Enum.filter(rows, &MapSet.member?(visible, &1.notice_id)),
         {:ok, detail} <- present(viewer, message, allowed),
         {:ok, proof} <- NotificationAuthority.merge_all(%{}, versions),
         {:ok, :current} <- NotificationAuthority.validate(authorize, proof) do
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

  defp members(recipient, id) do
    query =
      from(m in "message_members",
        join: n in "notice_facts",
        on: n.id == m.notice_id and n.recipient_id == m.recipient_id,
        where:
          m.recipient_id == ^recipient and m.message_id == ^id and m.active and
            is_nil(n.withdrawn_at),
        order_by: [desc: m.occurred_at, desc: m.id],
        limit: ^(@limit + 1),
        select: %{
          notice_id: n.id,
          actor_id: m.actor_id,
          generation: m.generation,
          time: m.occurred_at,
          source: n.occurrence_type,
          ref: n.occurrence_ref,
          scope: n.scope_ref
        }
      )

    Repo.all(query, prefix: @prefix)
  end

  defp present(viewer, message, [latest | _] = allowed) do
    unread =
      Enum.filter(allowed, fn row ->
        is_nil(message.read_at) and
          (message.shape == "single" or row.generation > message.read_through)
      end)

    counted = if message.unread, do: unread, else: allowed
    actors = counted |> Enum.map(& &1.actor_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    with {:ok, actor} <- actor(latest.actor_id),
         {:ok, target} <- target(viewer, message.id, latest) do
      {:ok,
       Map.merge(target, %{
         id: message.id,
         activity_type: message.group_type,
         activity_at: latest.time,
         read: unread == [],
         actor_count: length(actors),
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

  defp target(viewer, _, %{source: "publication", ref: ref, scope: scope}) do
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

  defp target(_, _, _), do: {:ok, %{}}
  defp unavailable, do: {:error, ErrorCat.inbox_unavailable()}
end
