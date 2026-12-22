defmodule GroupherServer.Messaging.Notices.Persist do
  @moduledoc """
  Owns grouped notification row persistence primitives.

  It creates, merges, finds and revokes rows without opening a transaction.
  Commands own transaction scope and mailbox projection synchronization.

      Notice command
          -> validate notification shape
          -> find or create/merge a grouped Notice row
          -> synchronize mailbox projection in the caller transaction

      Revoke command
          -> locate rows containing the actor
          -> remove that actor or delete the now-empty row
          -> update mailbox projection before commit

  This module performs persistence primitives only. It does not start a
  transaction or invalidate account caches; command owners coordinate those
  boundaries.
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{CMS, Accounts}

  alias GroupherServer.{Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Model.Embeds
  alias Messaging.Model.{Notice, NoticeActor}
  alias Helper.{Datetime, ORM}

  @notify_actions Messaging.Config.notify_actions() -- [:article_published]
  @notify_group_interval_hour Messaging.Config.notify_group_interval_hour()

  @doc """
  Creates or merges one grouped notification row.

  ## Examples

      Messaging.Notices.Persist.upsert(attrs, user)
  """
  @spec upsert(map(), User.t()) :: {:ok, Notice.t()} | {:error, term()}
  def upsert(attrs, %User{} = from_user) do
    from_user = Embeds.User.from_account_user(from_user)

    case find_existing(attrs, :latest_peroid) do
      {:ok, notify} -> merge_notification(notify, from_user)
      {:error, _} -> create_or_merge_notification(attrs, from_user)
    end
  end

  @doc """
  向同一未读互动通知精确加入多个成员，按实际顺序更新有界头像。

  ## Examples

      Messaging.Notices.Persist.upsert_group(notification_attrs, users)
  """
  def upsert_group(%{type: type} = attrs, users)
      when type in [:upvote, :collect] and users != [] do
    actors = Enum.map(users, &Embeds.User.from_account_user/1)

    case find_existing(attrs, :latest_peroid) do
      {:ok, notice} ->
        merge_interaction_members(notice, actors)

      {:error, _} ->
        [first | rest] = actors

        with {:ok, notice} <- create_or_merge_notification(attrs, first) do
          if rest == [], do: {:ok, notice}, else: merge_interaction_members(notice, rest)
        end
    end
  end

  @doc """
  Finds grouped notifications that contain the actor contribution.

  ## Examples

      Messaging.Notices.Persist.find_for_revoke(attrs, user)
  """
  @spec find_for_revoke(map(), User.t()) :: {:ok, list()} | {:error, term()}
  def find_for_revoke(attrs, %User{} = from_user) do
    attrs
    |> Map.put(:from_user, from_user)
    |> find_existing(:all)
  end

  @doc """
  Removes one actor from each grouped notification or deletes an empty row.

  ## Examples

      Messaging.Notices.Persist.revoke_rows(notifications, user)
  """
  @spec revoke_rows([Notice.t()], User.t()) :: {:ok, :pass} | {:error, term()}
  def revoke_rows(notifications, %User{} = from_user) do
    Enum.reduce_while(notifications, {:ok, :pass}, fn notice, _ ->
      case revoke_notice(notice, from_user) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc """
  移除永久脱离身份已投递的分组互动通知成员。

  ## Examples

      Messaging.Notices.Persist.detach_interaction_actor(user)
  """
  def detach_interaction_actor(%User{} = actor) do
    notices =
      Repo.all(
        from(n in Notice,
          join: a in NoticeActor,
          on: a.notice_id == n.id,
          where: a.user_id == ^actor.id and n.type in [:upvote, :collect],
          order_by: n.id
        )
      )

    recipients = notices |> Enum.map(& &1.user_id) |> Enum.uniq() |> Enum.sort()

    # The caller already holds the actor identity exclusively. Never wait
    # for another effect that has acquired a recipient before this actor.
    locked =
      Repo.all(
        from(u in User,
          where: u.id in ^recipients,
          order_by: u.id,
          select: u.id,
          lock: "FOR NO KEY UPDATE SKIP LOCKED"
        )
      )

    if locked == recipients do
      with {:ok, :pass} <- revoke_rows(notices, actor) do
        if Repo.exists?(from(a in NoticeActor, where: a.user_id == ^actor.id)) do
          {:error, :interaction_notice_cleanup_incomplete}
        else
          {:ok, recipients}
        end
      end
    else
      {:error, :interaction_identity_cleanup_busy}
    end
  end

  defp revoke_notice(%Notice{type: type} = notice, from_user) when type in [:upvote, :collect] do
    locked = Repo.one!(from(n in Notice, where: n.id == ^notice.id, lock: "FOR UPDATE"))

    {count, _} =
      Repo.delete_all(
        from(a in NoticeActor, where: a.notice_id == ^locked.id and a.user_id == ^from_user.id)
      )

    if count > 0 do
      members =
        Repo.all(
          from(a in NoticeActor,
            join: u in User,
            on: u.id == a.user_id,
            where: a.notice_id == ^locked.id,
            order_by: [desc: a.id],
            limit: 5,
            select: u
          )
        )

      if locked.from_users_count == 1 do
        ORM.delete(locked)
      else
        ORM.update_embed(locked, :from_users, normalize_embed_users(members), %{
          from_users_count: locked.from_users_count - 1
        })
      end
    else
      {:ok, :pass}
    end
  end

  defp revoke_notice(notify, from_user) do
    case length(notify.from_users) == 1 do
      true ->
        ORM.delete(notify)

      false ->
        from_users =
          notify.from_users
          |> normalize_embed_users()
          |> Enum.reject(&(&1.login == from_user.login))

        ORM.update_embed(notify, :from_users, from_users)
    end
  end

  defp merge_notification(%Notice{type: type} = notice, actor) when type in [:upvote, :collect] do
    merge_interaction_members(notice, [actor])
  end

  defp merge_notification(notify, from_user) do
    from_users =
      [from_user | normalize_embed_users(notify.from_users)]
      |> Enum.uniq_by(&Embeds.User.uniq_key/1)

    ORM.update_embed(notify, :from_users, from_users, %{from_users_count: length(from_users)})
  end

  defp merge_interaction_members(notice, actors) do
    {:ok, inserted} = record_actors(notice, actors)

    preview =
      Enum.reduce(actors, normalize_embed_users(notice.from_users), fn actor, members ->
        [actor | members]
        |> Enum.uniq_by(&Embeds.User.uniq_key/1)
        |> Enum.take(5)
      end)

    ORM.update_embed(notice, :from_users, preview, %{
      from_users_count: notice.from_users_count + inserted
    })
  end

  defp create_notification(attrs, from_user) do
    attrs = attrs |> Map.merge(%{from_users_count: 1}) |> normalize_type_attr()

    result =
      %Notice{}
      |> Ecto.Changeset.change(attrs)
      |> Ecto.Changeset.put_embed(:from_users, normalize_embed_users([from_user]))
      |> Ecto.Changeset.unique_constraint(:user_id, name: :notices_unread_group_uniq_idx)
      |> Repo.insert(mode: :savepoint)

    case result do
      {:ok, %Notice{type: type} = notice} when type in [:upvote, :collect] ->
        with {:ok, _} <- record_actor(notice, from_user) do
          {:ok, notice}
        end

      other ->
        other
    end
  end

  defp record_actor(notice, actor), do: record_actors(notice, [actor])

  defp record_actors(notice, actors) do
    now = DateTime.utc_now(:second)

    rows =
      Enum.map(actors, fn actor ->
        %{
          notice_id: notice.id,
          user_id: actor.user_id || actor.id,
          inserted_at: now,
          updated_at: now
        }
      end)

    {count, _} = Repo.insert_all(NoticeActor, rows, on_conflict: :nothing)
    {:ok, count}
  end

  defp create_or_merge_notification(attrs, from_user) do
    case create_notification(attrs, from_user) do
      {:ok, notify} ->
        {:ok, notify}

      {:error, %Ecto.Changeset{} = changeset} ->
        if unique_group_constraint_violated?(changeset) do
          with {:ok, notify} <- find_existing(attrs, :latest_peroid) do
            merge_notification(notify, from_user)
          end
        else
          {:error, changeset}
        end
    end
  end

  defp unique_group_constraint_violated?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn
      {:user_id, {_message, opts}} -> opts[:constraint] == :unique
      _ -> false
    end)
  end

  defp find_existing(%{type: :follow} = attrs, opt) do
    do_find_existing(Notice, attrs, opt)
  end

  defp find_existing(%{comment_id: comment_id} = attrs, opt) when not is_nil(comment_id) do
    %{thread: thread, article_id: article_id, comment_id: comment_id} = attrs

    Notice
    |> where(
      [n],
      n.thread == ^thread and n.article_id == ^article_id and n.comment_id == ^comment_id
    )
    |> do_find_existing(attrs, opt)
  end

  defp find_existing(attrs, opt) do
    %{thread: thread, article_id: article_id} = attrs

    Notice
    |> where([n], n.thread == ^thread and n.article_id == ^article_id)
    |> do_find_existing(attrs, opt)
  end

  defp do_find_existing(queryable, attrs, :latest_peroid) do
    %{user_id: user_id, type: type} = normalize_type_attr(attrs)

    query = if type in [:upvote, :collect], do: lock(queryable, "FOR UPDATE"), else: queryable

    query
    |> where([n], n.inserted_at >= ^interval_threshold_time() and n.user_id == ^user_id)
    |> where([n], n.type == ^type and n.read == false)
    |> order_by([n], desc: n.inserted_at, desc: n.id)
    |> limit(1)
    |> Repo.one()
    |> done_result()
  end

  defp do_find_existing(queryable, %{type: type, user_id: user_id, from_user: from_user}, :all)
       when type in [:upvote, :collect] do
    from(n in queryable,
      join: a in NoticeActor,
      on: a.notice_id == n.id,
      where: n.user_id == ^user_id and n.type == ^type and a.user_id == ^from_user.id
    )
    |> Repo.all()
    |> done_result()
  end

  defp do_find_existing(queryable, attrs, _opt) do
    %{user_id: user_id, type: type, from_user: from_user} = normalize_type_attr(attrs)

    queryable = where(queryable, [n], n.user_id == ^user_id and n.type == ^type)

    from(n in queryable,
      cross_join: fu in fragment("jsonb_array_elements(?)", n.from_users),
      where: fragment("?->>'login' = ?", fu, ^from_user.login)
    )
    |> Repo.all()
    |> done_result()
  end

  defp done_result(nil), do: {:error, nil}
  defp done_result(result), do: {:ok, result}

  defp interval_threshold_time do
    Datetime.now() |> Datetime.shift(hours: -@notify_group_interval_hour)
  end

  defp normalize_type_attr(attrs), do: attrs

  defp normalize_embed_users(users) do
    users |> Enum.map(&Embeds.User.normalize/1) |> Enum.filter(&Embeds.User.valid?/1)
  end

  @doc """
  Checks whether notification attributes use a supported action and provide its required fields.

  Required fields must be present and non-nil; this check does not query their database records.

  ## Examples

      iex> GroupherServer.Messaging.Notices.Persist.valid?(%{type: :follow, user_id: 1})
      true
      iex> GroupherServer.Messaging.Notices.Persist.valid?(%{type: :follow, user_id: nil})
      false
  """
  def valid?(%{type: type} = attrs) do
    type in @notify_actions and valid_attrs?(attrs)
  end

  defp valid_attrs?(%{type: :follow} = attrs), do: all_exist?(attrs, [:user_id])

  defp valid_attrs?(%{type: :upvote} = attrs) do
    all_exist?(attrs, [:article_id, :thread, :title, :user_id])
  end

  defp valid_attrs?(%{type: :collect} = attrs) do
    all_exist?(attrs, [:article_id, :thread, :title, :user_id])
  end

  defp valid_attrs?(%{type: :comment} = attrs) do
    all_exist?(attrs, [:article_id, :thread, :title, :comment_id, :user_id])
  end

  defp valid_attrs?(%{type: :reply} = attrs) do
    all_exist?(attrs, [:article_id, :thread, :title, :comment_id, :user_id])
  end

  defp valid_attrs?(%{type: type} = attrs)
       when type in [:ticket_status, :ticket_update, :ticket_visibility] do
    all_exist?(attrs, [:article_id, :thread, :title, :user_id])
  end

  defp valid_attrs?(_attrs), do: false

  defp all_exist?(attrs, keys) when is_map(attrs) and is_list(keys) do
    Enum.all?(keys, &(Map.has_key?(attrs, &1) and not is_nil(attrs[&1])))
  end
end
