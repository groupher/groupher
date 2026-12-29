defmodule GroupherServer.Messaging.NotificationSnapshot do
  @moduledoc """
  仅在隔离验证中解析已提交的首发事件。输出不可变来源证据，确认由调用方另行提供。

      committed Outbox record -> captured audience and source -> isolated facts
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User

  alias CMS.Model.{
    Article,
    ArticleBindingTrash,
    ArticleLifecycle,
    BindingInstance,
    CommunityAdmin,
    CommunityLifecycle
  }

  alias CMS.Outbox.Event
  alias Messaging.NotificationStore

  @threads %{"post" => :post, "blog" => :blog, "changelog" => :changelog, "doc" => :doc}

  @doc "只从事件读取原始作者和名单。业务发生及时间须由来源明确提供。"
  def capture(
        %Event{
          event: "article.first_published_notification",
          resource_type: "article",
          resource_id: id,
          contract_version: 1,
          data: %{
            "article_id" => id,
            "community_id" => community,
            "author" => %{"id" => actor, "user_id" => actor},
            "notify_user_ids" => recipients,
            "binding_instance_id" => instance_id,
            "title" => title,
            "thread" => thread
          }
        } = event,
        ref,
        time
      )
      when is_integer(instance_id) and instance_id > 0 and is_list(recipients) and
             is_integer(actor) and actor > 0 and is_integer(community) and
             community > 0 and
             is_binary(title) and is_binary(thread) do
    with {:ok, ^id} <- Ecto.UUID.cast(id),
         {:ok, _} <- Ecto.UUID.cast(event.id),
         {:ok, _} <- Ecto.UUID.cast(event.operation_ref),
         {:ok, ^ref} <- Ecto.UUID.cast(ref),
         true <- Map.has_key?(@threads, thread),
         true <- is_struct(time, DateTime),
         true <- Enum.all?(recipients, &(is_integer(&1) and &1 > 0)) do
      {:ok,
       Enum.map(Enum.uniq(recipients), fn recipient ->
         %{
           recipient_id: recipient,
           actor_id: actor,
           scope: {:community, community},
           source: {:publication, ref},
           occurred_at: time
         }
       end)}
    else
      _ -> {:error, :invalid_snapshot}
    end
  end

  def capture(_, _, _), do: {:error, :invalid_snapshot}

  @doc "按独立业务发生冻结首发名单和原内容。来源必须提供确认后的发生及业务时间。"
  def persist_publication(event, %{
        proof: :confirmed,
        occurrence_ref: ref,
        occurred_at: %DateTime{} = time
      }) do
    with {:ok, facts} <- capture(event, ref, time) do
      Repo.transact_result(fn ->
        with {:ok, _} <-
               NotificationStore.create_batch(Enum.map(facts, &Map.put(&1, :proof, :confirmed))) do
          freeze(event, ref, time, facts)
        end
      end)
    end
  end

  def persist_publication(_, _), do: {:error, :invalid_snapshot}

  defp freeze(event, ref, time, facts) do
    now = DateTime.utc_now()
    data = event.data
    author = Map.take(data["author"], ~w(id user_id login avatar nickname))

    snapshot = %{
      event_id: Ecto.UUID.dump!(event.id),
      operation_ref: Ecto.UUID.dump!(event.operation_ref),
      occurrence_ref: ref,
      community_id: data["community_id"],
      article_id: Ecto.UUID.dump!(event.resource_id),
      binding_instance_id: data["binding_instance_id"],
      thread: data["thread"],
      author_id: author["id"],
      author_snapshot: author,
      title: data["title"],
      occurred_at: time
    }

    result =
      Repo.insert_all(
        "publication_snapshots",
        [Map.merge(snapshot, %{inserted_at: now, updated_at: now})],
        prefix: "messaging",
        on_conflict: :nothing
      )

    case result do
      {1, _} ->
        rows =
          for fact <- facts do
            %{
              event_id: snapshot.event_id,
              recipient_id: fact.recipient_id,
              community_id: snapshot.community_id,
              occurrence_ref: ref,
              scope_type: "community",
              occurrence_type: "publication",
              inserted_at: now,
              updated_at: now
            }
          end

        Repo.insert_all("publication_recipients", rows, prefix: "messaging")
        {:ok, :captured}

      {0, _} ->
        verify_snapshot(snapshot, facts)
    end
  end

  defp verify_snapshot(snapshot, facts) do
    query =
      from(s in "publication_snapshots",
        where:
          s.community_id == ^snapshot.community_id and
            s.occurrence_ref == ^snapshot.occurrence_ref,
        lock: "FOR UPDATE",
        select: %{
          event_id: s.event_id,
          operation_ref: s.operation_ref,
          article_id: s.article_id,
          binding_instance_id: s.binding_instance_id,
          author_id: s.author_id,
          author_snapshot: s.author_snapshot,
          title: s.title,
          thread: s.thread,
          occurred_at: s.occurred_at,
          redacted_at: s.redacted_at
        }
      )

    stored = Repo.one(query, prefix: "messaging")

    if stored && stored.redacted_at do
      {:error, :redacted}
    else
      verify_replay(stored, snapshot, facts)
    end
  end

  defp verify_replay(nil, _, _), do: {:error, :snapshot_conflict}

  defp verify_replay(stored, snapshot, facts) do
    recipients =
      Repo.all(
        from(r in "publication_recipients",
          where: r.event_id == ^stored.event_id,
          select: r.recipient_id
        ),
        prefix: "messaging"
      )

    same =
      Map.drop(stored, [:redacted_at, :occurred_at, :event_id]) ==
        Map.drop(snapshot, [:community_id, :occurrence_ref, :occurred_at, :event_id]) and
        DateTime.compare(stored.occurred_at, snapshot.occurred_at) == :eq

    if same and MapSet.new(recipients) == MapSet.new(facts, & &1.recipient_id) do
      {:ok, :replayed}
    else
      {:error, :snapshot_conflict}
    end
  end

  @doc "原作者快照去敏与原收件人修订、事实撤回同事务，保留终局防重证据。"
  def redact_author(author_id) when is_integer(author_id) and author_id > 0 do
    Repo.transact_result(fn ->
      query =
        from(s in "publication_snapshots",
          where: s.author_id == ^author_id and is_nil(s.redacted_at)
        )

      events = Repo.all(from(s in query, select: s.event_id), prefix: "messaging")

      rows =
        Repo.all(
          from(r in "publication_recipients",
            join: n in "notice_facts",
            on:
              n.recipient_id == r.recipient_id and n.scope_type == r.scope_type and
                n.scope_ref == r.community_id and n.occurrence_type == r.occurrence_type and
                n.occurrence_ref == r.occurrence_ref,
            where: r.event_id in ^events,
            select: {r.recipient_id, n.id},
            order_by: r.recipient_id
          ),
          prefix: "messaging"
        )

      recipients = Enum.uniq(Enum.map(rows, &elem(&1, 0)))

      locked =
        Repo.all(
          from(u in User,
            where: u.id in ^recipients,
            order_by: u.id,
            select: u.id,
            lock: "FOR NO KEY UPDATE"
          )
        )

      with true <- locked == recipients,
           now = DateTime.utc_now(),
           {count, _} <-
             Repo.update_all(
               from(s in query, where: s.event_id in ^events),
               [set: [redacted_at: now, title: nil, author_snapshot: nil, updated_at: now]],
               prefix: "messaging"
             ),
           true <- count == length(events),
           {:ok, :retired} <- NotificationStore.retire_and_redact(rows, author_id, now) do
        {:ok, count}
      else
        _ -> {:error, :unavailable}
      end
    end)
  end

  @doc "按原文章和社区批量核对首发事实。其他来源的候选交由各自权威核验。"
  def authorized(recipient, ids) when is_list(ids) do
    with {:ok, visible, _} <- authorized(recipient, {:scoped, ids}), do: {:ok, visible}
  end

  def authorized(recipient, {:scoped, ids}) when is_list(ids) and length(ids) <= 500 do
    query =
      from(n in "notice_facts",
        join: r in "publication_recipients",
        on:
          r.recipient_id == n.recipient_id and
            r.scope_type == n.scope_type and r.community_id == n.scope_ref and
            r.occurrence_type == n.occurrence_type and r.occurrence_ref == n.occurrence_ref,
        join: s in "publication_snapshots",
        on:
          s.event_id == r.event_id and s.community_id == r.community_id and
            s.occurrence_ref == r.occurrence_ref and s.occurred_at == n.occurred_at,
        join: member in "message_members",
        on:
          member.notice_id == n.id and member.recipient_id == n.recipient_id and
            member.active and member.actor_id == s.author_id,
        left_join: admin in CommunityAdmin,
        on: admin.community_id == r.community_id and admin.user_id == r.recipient_id,
        join: lifecycle in CommunityLifecycle,
        on: lifecycle.community_id == r.community_id,
        left_join: instance in BindingInstance,
        on: instance.id == s.binding_instance_id and is_nil(instance.closed_at),
        left_join: trash in ArticleBindingTrash,
        on: trash.binding_id == instance.physical_binding_id,
        where:
          n.recipient_id == ^recipient and n.id in ^ids and is_nil(n.withdrawn_at) and
            is_nil(s.redacted_at) and not is_nil(s.binding_instance_id),
        select: %{
          notice_id: n.id,
          eligible: member.visible and not is_nil(admin.id),
          article_id: s.article_id,
          binding_instance_id: s.binding_instance_id,
          author_id: s.author_id,
          community_id: s.community_id,
          binding_visible: not is_nil(instance.id) and is_nil(trash.id),
          version: lifecycle.version,
          thread: s.thread
        }
      )

    with true <- Repo.in_transaction?(),
         %User{} = viewer <- Repo.get(User, recipient),
         targets <- Repo.all(query, prefix: "messaging"),
         true <- length(targets) == length(Enum.uniq(ids)),
         versions = Map.new(targets, &{&1.community_id, &1.version}),
         {:ok, :current} <- CMS.verify_article_inbox_community_versions(versions) do
      visible =
        targets
        |> Enum.filter(& &1.eligible)
        |> Enum.group_by(& &1.thread)
        |> Enum.flat_map(fn {thread, rows} ->
          allowed_targets(viewer, Map.fetch!(@threads, thread), rows)
        end)

      proofs =
        Map.new(targets, fn target ->
          dependency = %{
            Integer.to_string(target.community_id) => target.version,
            "binding:#{target.binding_instance_id}" => binding_state(target.binding_visible)
          }

          {target.notice_id, dependency}
        end)

      {:ok, MapSet.new(visible), proofs}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "核对私有成员变更后的扫描边界，失效的扫描重新构建。"
  def verify_private_versions(versions) when map_size(versions) == 0, do: {:ok, :current}

  def verify_private_versions(versions) do
    ids = Enum.map(versions, fn {"private:" <> id, _} -> String.to_integer(id) end)

    current =
      Repo.all(
        from(d in "private_communities",
          prefix: "cms",
          where: d.community_id in ^ids,
          order_by: d.community_id,
          lock: "FOR SHARE SKIP LOCKED",
          select: {d.community_id, d.boundary}
        )
      )
      |> Map.new(fn {id, boundary} -> {"private:#{id}", boundary} end)

    if current == versions, do: {:ok, :current}, else: {:error, :stale_scan}
  end

  @doc "复验首发扫描捕获的文章生命周期修订，跳过正在变更的行。"
  def verify_article_lifecycles(versions) when map_size(versions) == 0, do: {:ok, :current}

  def verify_article_lifecycles(versions) do
    ids = Enum.map(versions, fn {"article:" <> id, _} -> id end)

    current =
      Repo.all(
        from(a in ArticleLifecycle,
          where: a.article_id in ^ids,
          order_by: a.article_id,
          lock: "FOR SHARE SKIP LOCKED",
          select: {a.article_id, a.version}
        )
      )
      |> Map.new(fn {id, version} -> {"article:#{id}", version} end)

    if current == versions, do: {:ok, :current}, else: {:error, :stale_scan}
  end

  @doc "读取原逻辑绑定的标签修订，缺失或中断的历史使用零值。"
  def tag_versions(ids) do
    rows =
      Repo.all(from(i in BindingInstance, where: i.id in ^ids, select: {i.id, i.tag_revision}))

    versions = Map.new(rows, fn {id, revision} -> {id, revision || 0} end)

    if map_size(versions) == length(Enum.uniq(ids)) do
      {:ok, versions}
    else
      {:error, :unavailable}
    end
  end

  @doc "标签变化后使旧扫描失效，重读时重新核验原条件。"
  def verify_tag_versions(versions) when map_size(versions) == 0, do: {:ok, :current}

  def verify_tag_versions(versions) do
    expected =
      Map.new(versions, fn {"tag:" <> id, revision} -> {String.to_integer(id), revision} end)

    if tag_versions(Map.keys(expected)) == {:ok, expected} do
      {:ok, :current}
    else
      {:error, :stale_scan}
    end
  end

  @doc "批量复验管理员首发原绑定的开放和社区隐藏状态。"
  def verify_binding_visibility(dependencies) when map_size(dependencies) == 0 do
    {:ok, :current}
  end

  def verify_binding_visibility(dependencies) do
    ids = Map.keys(dependencies)

    visible =
      Repo.all(
        from(i in BindingInstance,
          left_join: trash in ArticleBindingTrash,
          on: trash.binding_id == i.physical_binding_id,
          where: i.id in ^ids and is_nil(i.closed_at) and is_nil(trash.id),
          select: i.id
        )
      )
      |> MapSet.new()

    if Enum.all?(dependencies, fn {id, state} ->
         binding_state(MapSet.member?(visible, id)) == state
       end) do
      {:ok, :current}
    else
      {:error, :stale_scan}
    end
  end

  defp binding_state(true), do: 1
  defp binding_state(false), do: 2

  defp allowed_targets(viewer, thread, rows) do
    context =
      if thread == :doc,
        do: CMS.gate_context_scope_doc_public(),
        else: CMS.gate_context_scope_article_public(thread)

    types = %{
      notice_id: :integer,
      article_id: Ecto.UUID,
      community_id: :integer,
      binding_instance_id: :integer,
      author_id: :integer
    }

    keys =
      Enum.map(rows, fn row ->
        row |> Map.take(Map.keys(types)) |> Map.update!(:article_id, &Ecto.UUID.load!/1)
      end)

    case CMS.gate_scope(Article, viewer, :read, context) do
      %Ecto.Query{} = query ->
        Repo.all(
          from([resource, gate_community: community, gate_article_binding: binding] in query,
            join: instance in BindingInstance,
            on: instance.physical_binding_id == binding.id and is_nil(instance.closed_at),
            join: author in assoc(resource, :author),
            join: target in values(keys, types),
            on:
              target.article_id == resource.id and target.community_id == community.id and
                target.binding_instance_id == instance.id and instance.article_id == resource.id and
                instance.community_id == community.id and target.author_id == author.user_id,
            select: target.notice_id
          )
        )

      _ ->
        []
    end
  end

  @doc "按原社区复查当前文章访问资格，授权后只返回冻结内容。"
  def publication(recipient, event_id) do
    Repo.transact_result(fn ->
      with {:ok, event_id} <- Ecto.UUID.dump(event_id),
           %User{} <-
             Repo.one(from(u in User, where: u.id == ^recipient, lock: "FOR NO KEY UPDATE")),
           snapshot when not is_nil(snapshot) <- visible_publication(recipient, event_id),
           {:ok, visible} <- authorized(recipient, [snapshot.notice_id]),
           true <- MapSet.member?(visible, snapshot.notice_id) do
        {:ok,
         %{
           "article_id" => Ecto.UUID.load!(snapshot.article_id),
           "title" => snapshot.title,
           "thread" => snapshot.thread,
           "author" => snapshot.author
         }}
      else
        _ -> {:error, :unavailable}
      end
    end)
  end

  defp visible_publication(recipient, event_id) do
    query =
      from(s in "publication_snapshots",
        join: r in "publication_recipients",
        on: r.event_id == s.event_id,
        join: n in "notice_facts",
        on:
          n.recipient_id == r.recipient_id and n.scope_type == r.scope_type and
            n.scope_ref == r.community_id and n.occurrence_type == r.occurrence_type and
            n.occurrence_ref == r.occurrence_ref,
        join: m in "messages",
        on: m.single_notice_id == n.id,
        join: member in "message_members",
        on: member.message_id == m.id and member.notice_id == n.id,
        where:
          r.recipient_id == ^recipient and s.event_id == ^event_id and is_nil(s.redacted_at) and
            is_nil(n.withdrawn_at) and m.visible and member.active and member.visible,
        select: %{
          article_id: s.article_id,
          community_id: s.community_id,
          notice_id: n.id,
          title: s.title,
          thread: s.thread,
          author: s.author_snapshot
        }
      )

    Repo.one(query, prefix: "messaging")
  end

  @doc "取原文章和社区中尚未去敏的冻结名单，供状态变更在原事务中失效引用。"
  def recipient_ids(article_ids, communities) do
    ids = Enum.map(article_ids, &Ecto.UUID.dump!/1)

    query =
      from(s in "publication_snapshots",
        join: r in "publication_recipients",
        on: s.event_id == r.event_id,
        where: s.article_id in ^ids and is_nil(s.redacted_at),
        distinct: true,
        select: r.recipient_id
      )

    query =
      case communities do
        :all -> query
        ids -> where(query, [s, _], s.community_id in ^ids)
      end

    Repo.all(query, prefix: "messaging")
  end
end
