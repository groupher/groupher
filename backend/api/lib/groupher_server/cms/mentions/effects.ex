defmodule GroupherServer.CMS.Mentions.Effects do
  @moduledoc """
  已选正文的直接提及关系 -> 当前实例通知 -> 原邮箱交付。
  首层 Post 评论先冻结通知，待评论投影完成后再入队。
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias CMS.Mentions.Query
  alias Query.Visibility
  alias CMS.Model.{Article, ArticlePublic, Comment, Community}
  alias CMS.Outbox.{DedupeKey, Event}

  @types ~w(post blog changelog doc comment)a
  @keys ~w(source_type source_ref binding_id community_id binding_ref selection_ref body_hash instance_ids)

  def capture(%{selection_key: {:ticket, _, _, _}}, _, _, _, _), do: {:ok, nil}

  def capture(selection, source, previous, current, mode) do
    {type, ref, _, version} = selection.selection_key

    ids =
      for row <- current,
          row.reference_type == :inline_mention,
          is_integer(row.target_user_id),
          row.target_user_id != source.author_id,
          do: row.id

    old = Enum.map(previous, & &1.id)
    pending = if Enum.any?(ids, &(&1 in old)), do: pending(type, ref, source), else: []
    eligible = Enum.sort((ids -- old) ++ Enum.filter(ids, &(&1 in pending)))

    case eligible do
      [] ->
        {:ok, nil}

      ids ->
        data = %{
          "source_type" => to_string(type),
          "source_ref" => ref,
          "binding_id" => selection.binding_id,
          "binding_ref" => selection.binding_ref,
          "community_id" => selection.community_id,
          "selection_ref" => version,
          "body_hash" => Map.get(source, :body_hash),
          "instance_ids" => ids
        }

        case mode do
          :deferred -> {:ok, data}
          :direct -> enqueue(data, selection.operation_ref)
        end
    end
  end

  defp pending(type, ref, source) do
    resource = "#{type}:#{ref}"
    direct = dynamic([e], e.event == "mention.notify" and e.resource_id == ^resource)
    creation = pending_creation(type, ref, source)

    events =
      Repo.all(
        from(e in Event, where: ^dynamic([e], ^direct or ^creation), select: {e.data, e.status})
      )

    consumed =
      Enum.flat_map(events, fn {data, _} -> Map.get(data, "consumed_instance_ids", []) end)

    waiting =
      Enum.flat_map(events, fn
        {_, :done} -> []
        {%{"mention_notification" => %{"instance_ids" => ids}}, _} -> ids
        {data, _} -> Map.get(data, "instance_ids", [])
      end)

    Enum.uniq(waiting) -- consumed
  end

  defp pending_creation(:comment, id, source) do
    dynamic(
      [e],
      e.event == "comment.post_created" and e.resource_id == ^source.parent_id and
        is_nil(e.projections_applied_at) and e.data["mention_notification"]["source_ref"] == ^id
    )
  end

  defp pending_creation(_, _, _), do: dynamic(false)

  def enqueue(data, operation_ref) do
    resource = resource_id(data)

    CMS.Outbox.send(%{
      event: "mention.notify",
      resource_type: "mention_source",
      resource_id: resource,
      worker: GroupherServer.Jobs.CMSMentionNotifier,
      operation_ref: operation_ref,
      dedupe_key:
        DedupeKey.encode([
          resource,
          data["binding_ref"],
          data["selection_ref"],
          data["instance_ids"]
        ]),
      data: data
    })
  end

  def payload_projection("mention.notify", data) do
    if valid?(data) do
      Event.project_fields(data, @keys)
    else
      {:error, :invalid_mention_notification_event}
    end
  end

  def valid?(
        %{
          "source_type" => type,
          "source_ref" => ref,
          "selection_ref" => revision,
          "body_hash" => hash,
          "instance_ids" => ids
        } = data
      ) do
    Enum.all?(~w(binding_id community_id binding_ref), &positive?(data[&1])) and
      is_list(ids) and ids != [] and Enum.all?(ids, &uuid?/1) and Enum.sort(Enum.uniq(ids)) == ids and
      case type do
        "comment" ->
          positive?(ref) and positive?(revision) and is_binary(hash) and hash != ""

        _ ->
          type in Enum.map(@types, &to_string/1) and uuid?(ref) and uuid?(revision) and
            is_nil(hash)
      end
  end

  def valid?(_), do: false
  defp positive?(id), do: is_integer(id) and id > 0
  defp uuid?(id), do: is_binary(id) and byte_size(id) == 36 and Ecto.UUID.cast(id) == {:ok, id}
  defp resource_id(data), do: "#{data["source_type"]}:#{data["source_ref"]}"

  def deliver(event) do
    if valid?(event.data) and event.resource_id == resource_id(event.data) do
      case Repo.transact_result(fn -> record(event) end) do
        {:ok, users} ->
          _ = Accounts.mailbox_invalidate_users(users)
          {:ok, :pass}

        {:error, :stale_mention_selection} ->
          {:ok, :stale_or_removed_source}

        {:error, :content_not_public} ->
          defer_or_expire(event)

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:error, :invalid_mention_notification_event}
    end
  end

  # 仅沿用现役通知的受限交付窗口，关系与终局凭据独立保留。
  defp defer_or_expire(event) do
    remaining = 7 * 86_400 - DateTime.diff(DateTime.utc_now(), event.inserted_at)

    if remaining > 0 do
      {:defer, min(3600, remaining)}
    else
      {:ok, :expired_restricted_source}
    end
  end

  defp record(%Event{data: data} = event) do
    type = Enum.find(@types, &(to_string(&1) == data["source_type"]))

    scope = %{
      binding_id: data["binding_id"],
      community_id: data["community_id"],
      instance_id: data["binding_ref"]
    }

    key = {type, data["source_ref"], scope, data["selection_ref"]}

    with {:ok, source} <- Query.lock_selection(key),
         true <- Map.get(source, :body_hash) == data["body_hash"],
         {:ok, rows} <- Query.current(key),
         {:ok, users} <- recipients(key, source, rows, data["instance_ids"]),
         {:ok, _} <-
           event
           |> Event.changeset(%{
             data: Map.put(data, "consumed_instance_ids", data["instance_ids"])
           })
           |> Repo.update() do
      {:ok, users}
    else
      false -> {:error, :stale_mention_selection}
      {:error, _} = error -> error
    end
  end

  defp recipients({type, id, scope, _}, source, rows, ids) do
    refs = if type == :comment, do: {:comment, id}, else: {:article, id}
    community = Repo.get!(Community, scope.community_id)

    with {:ok, nodes} <- Visibility.resolve(community, [refs]),
         %{scope_ref: binding} when binding == scope.instance_id <- nodes[refs] do
      users =
        for row <- rows,
            row.id in ids,
            row.reference_type == :inline_mention,
            is_integer(row.target_user_id),
            row.target_user_id != source.author_id,
            do: row.target_user_id

      content = if type == :comment, do: Repo.get!(Comment, id), else: Repo.get!(Article, id)
      article_id = Map.get(source, :parent_id, id)
      public = Repo.get!(ArticlePublic, article_id)

      info = %{
        article_id: article_id,
        comment_id: Map.get(content, :article_id) && id,
        thread: content.thread,
        title: public.title
      }

      author = Repo.get!(Accounts.Model.User, source.author_id)
      Messaging.record_mention_recipients_in_transaction(content, info, users, author)
    else
      {:error, _} = error -> error
      _ -> {:error, :content_not_public}
    end
  end
end
