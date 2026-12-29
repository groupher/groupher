defmodule GroupherServer.CMS.Comments.NoticeFact do
  @moduledoc """
  Post 评论与回复共用评论发生 ID。原命令在选版后冻结直接角色和 R，
  每个收件人只生成一个定向事件。

      Comment -> NoticeFact -> EventHub
  """
  use GroupherServer.EventHub, test_only: false
  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Model.{Article, Author, Comment, CommentReply}

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @identity [:comment_id, :recipient_id, :scope_ref, :occurrence_ref]
  @optional [
    :relation_ref,
    :generation,
    :enabled,
    :preference_ref,
    :source_thread,
    :private_boundary,
    :private_member_id
  ]
  @mention_only_threads [:doc, :blog, :changelog]
  @mention_only_sources Enum.map(@mention_only_threads, &Atom.to_string/1)
  @proof [
    :article_ref,
    :community_ref,
    :physical_binding_id,
    :actor_id,
    :role,
    :target_ref,
    :role_recipient,
    :selection_ref,
    :body_hash
  ]
  @anchor [:comment_id, :scope_ref, :article_ref, :actor_id, :physical_binding_id]
  event(:post_comment_started,
    required: @anchor,
    identity: [:comment_id],
    optional: [:source_thread],
    compare: (@anchor -- [:comment_id]) ++ [:source_thread],
    validator: :valid_anchor?,
    require_suboperation: true,
    retention: :retain
  )

  event(:post_comment_opened,
    required: @anchor ++ [:selection_ref, :body_hash],
    identity: [:comment_id],
    optional: [:source_thread],
    compare: (@anchor -- [:comment_id]) ++ [:selection_ref, :body_hash, :source_thread],
    validator: :valid_anchor?,
    require_suboperation: true,
    retention: :retain
  )

  event(:post_comment_noticed,
    required: @identity ++ @proof,
    identity: @identity,
    optional: @optional,
    compare: @proof ++ @optional,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  event(:post_comment_notice_rechecked,
    required: [:comment_id, :recipient_id, :change_ref, :origin_ref],
    identity: [:origin_ref, :change_ref],
    compare: [:comment_id, :recipient_id],
    validator: :valid_change?,
    require_suboperation: true,
    retention: :retain
  )

  event(:post_comment_review_page,
    required: [:article_ref, :target_ref, :change_ref, :cursor],
    identity: [:article_ref, :target_ref, :change_ref, :cursor],
    optional: [:community_id],
    compare: [:community_id],
    validator: :valid_review_page?,
    require_suboperation: true,
    retention: :retain
  )

  event(:doc_comment_notice_deferred,
    required: [:origin_ref],
    identity: [:origin_ref],
    optional: [:expires_at],
    compare: [:expires_at],
    validator: :valid_doc_wait?,
    require_suboperation: true,
    retention: :retain
  )

  def valid_doc_wait?(data) do
    is_binary(data.origin_ref) and Ecto.UUID.cast(data.origin_ref) == {:ok, data.origin_ref} and
      (is_nil(data[:expires_at]) or (is_integer(data.expires_at) and data.expires_at > 0))
  end

  defdelegate valid_review_page?(payload), to: CMS.Comments.NoticeReview, as: :valid?

  @doc "仅显式装配独立评论工作，不注册默认路由。"
  def registry! do
    case EventHub.live_registry(:direct_mentions) do
      {:ok, registry} -> registry
      {:error, :event_hub_disabled} -> closed_registry!()
      {:error, reason} -> raise ArgumentError, "comment notice registry unavailable: #{reason}"
    end
  end

  if @test_build do
    defp closed_registry! do
      if Application.get_env(:groupher_server, :post_comment_joint, false) do
        EventHub.assemble_fixture!(
          [__MODULE__, CMS.Comments.NoticeDelivery, CMS.Comments.NoticeReview],
          [post_comment_notice: :runner, post_comment_review: :runner],
          [
            post_comment_started: "原创建范围锚点",
            post_comment_opened: "首次可见凭据",
            doc_comment_notice_deferred: "原 Doc 等待凭据"
          ],
          [],
          %{instance: "meh-07", build: "comment-v2"}
        )
      else
        EventHub.comment_outbox!()
      end
    end
  else
    defp closed_registry!, do: EventHub.comment_outbox!()
  end

  @doc "Post 评论统一登记原事实。关闭 EventHub 时使用原 Outbox 传输。"
  def enabled?(%Comment{thread: thread}) when thread in [:post | @mention_only_threads] do
    EventHub.comment_outbox_ready?()
  end

  def enabled?(_), do: false

  @doc "避免同一提及同时进入旧通知队列。"
  def capture_mode(comment, fallback) do
    if enabled?(comment), do: :deferred, else: fallback
  end

  @doc false
  def valid_anchor?(data) do
    Ecto.UUID.cast(data.article_ref) == {:ok, data.article_ref} and
      Enum.all?(
        [data.comment_id, data.scope_ref, data.actor_id, data.physical_binding_id],
        &(is_integer(&1) and &1 > 0)
      ) and
      valid_thread?(data) and
      (not Map.has_key?(data, :selection_ref) or
         (is_integer(data.selection_ref) and data.selection_ref > 0 and is_binary(data.body_hash)))
  end

  def valid_change?(data) do
    is_integer(data.comment_id) and data.comment_id > 0 and
      is_integer(data.recipient_id) and data.recipient_id > 0 and
      Ecto.UUID.cast(data.change_ref) == {:ok, data.change_ref} and
      Ecto.UUID.cast(data.origin_ref) == {:ok, data.origin_ref}
  end

  def valid?(data) do
    Enum.all?(
      [
        data.comment_id,
        data.recipient_id,
        data.scope_ref,
        data.physical_binding_id,
        data.actor_id,
        data.role_recipient,
        data.selection_ref
      ],
      fn id -> is_integer(id) and id in 1..9_223_372_036_854_775_807 end
    ) and
      data.actor_id != data.recipient_id and
      Ecto.UUID.cast(data.article_ref) == {:ok, data.article_ref} and
      is_binary(data.community_ref) and data.community_ref != "" and
      is_binary(data.body_hash) and data.body_hash != "" and valid_role?(data) and
      (is_nil(data[:relation_ref]) or
         Ecto.UUID.cast(data.relation_ref) == {:ok, data.relation_ref}) and
      (data.role_recipient == data.recipient_id or not is_nil(data[:relation_ref])) and
      valid_thread?(data) and (source_thread(data) == :post or not is_nil(data[:relation_ref])) and
      valid_occurrence?(data) and valid_channel?(data) and valid_audience?(data)
  end

  defp valid_audience?(%{private_boundary: boundary, private_member_id: id}) do
    is_integer(boundary) and boundary > 0 and is_integer(id) and id > 0
  end

  defp valid_audience?(data) do
    not Map.has_key?(data, :private_boundary) and not Map.has_key?(data, :private_member_id)
  end

  @doc "只解释已核验事实的来源类型，早期事实缺省为 Post。"
  def source_thread(%{source_thread: "doc"}), do: :doc
  def source_thread(%{source_thread: "blog"}), do: :blog
  def source_thread(%{source_thread: "changelog"}), do: :changelog
  def source_thread(_), do: :post

  defp valid_thread?(data), do: data[:source_thread] in [nil | @mention_only_sources]

  defp valid_occurrence?(data) do
    data.occurrence_ref == Integer.to_string(data.comment_id) or
      (Ecto.UUID.cast(data.occurrence_ref) == {:ok, data.occurrence_ref} and
         not is_nil(data[:relation_ref]))
  end

  defp valid_channel?(data) do
    case Map.take(data, [:generation, :enabled, :preference_ref]) do
      %{generation: gen, enabled: enabled, preference_ref: ref} ->
        is_integer(gen) and gen > 0 and is_boolean(enabled) and Ecto.UUID.cast(ref) == {:ok, ref}

      empty ->
        map_size(empty) == 0
    end
  end

  defp valid_role?(%{role: "comment", target_ref: target, article_ref: target}), do: true
  defp valid_role?(%{role: "reply", target_ref: id}), do: is_integer(id) and id > 0
  defp valid_role?(_), do: false

  @doc "原直接角色只指向文章作者或直属父评论作者。"
  def role(%Comment{root_comment_id: nil} = comment) do
    with %Article{} = article <- Repo.get(Article, comment.article_id),
         %Author{} = author <- Repo.get(Author, article.author_id) do
      {:ok, %{role: "comment", target_ref: article.id, role_recipient: author.user_id}}
    else
      _ -> {:error, :unverified_comment_source}
    end
  end

  def role(%Comment{} = comment) do
    with %CommentReply{} = reply <- Repo.get_by(CommentReply, comment_id: comment.id),
         %Comment{} = parent <- Repo.get(Comment, reply.reply_to_comment_id),
         true <-
           parent.article_id == comment.article_id and comment.reply_to_comment_id == parent.id do
      {:ok, %{role: "reply", target_ref: parent.id, role_recipient: parent.author_id}}
    else
      _ -> {:error, :unverified_comment_source}
    end
  end

  # 隔离装配仅存在于测试构建，生产命令图不经过动态事件注册。
  import Ecto.Query
  alias GroupherServer.{Accounts, Messaging, Subs}
  alias Accounts.Model.User
  alias CMS.Model.{CommentBody, BindingInstance}
  alias EventHub.Meta
  alias CMS.Comments.NoticeReview

  @doc "内容撤下或删除时只唤醒原创建事件已有的去向，不重建发生。"
  def recheck_in_transaction(comment, operation, changed) do
    if enabled?(comment) and changed != [] do
      with {:ok, _} <- recheck_subscription(comment, operation, changed) do
        recheck(comment, operation, changed)
      end
    else
      {:ok, :outside}
    end
  end

  @recheck_page 50

  defp recheck_subscription(%Comment{thread: :post} = comment, operation, changed) do
    CMS.Comments.ResourceSubscription.recheck(comment, operation, changed)
  end

  defp recheck_subscription(_, _, _), do: {:ok, :outside}

  defp recheck_subscription_review(%Comment{thread: :post} = comment, operation) do
    Subs.recheck_post_review_in_transaction(comment.article_id, comment.id, operation)
  end

  defp recheck_subscription_review(_, _), do: {:ok, :outside}

  defp recheck(comment, operation, changed) do
    id = Integer.to_string(comment.id)
    own = dynamic([e], fragment("?->>'comment_id' = ?", e.payload, ^id))

    affected =
      case changed do
        :all ->
          dynamic(
            [e],
            ^own or
              (fragment("?->>'role' = 'reply'", e.payload) and
                 fragment("?->>'target_ref' = ?", e.payload, ^id))
          )

        refs ->
          dynamic(
            [e],
            ^own and
              fragment("?->>'relation_ref' = ANY(?)", e.payload, type(^refs, {:array, :string}))
          )
      end

    query =
      from(e in EventHub.Model.Event,
        where:
          e.type == "post_comment_noticed" and
            fragment("?->>'article_ref' = ?", e.payload, ^comment.article_id),
        where: ^affected,
        order_by: [asc: e.business_key],
        limit: @recheck_page
      )

    recheck_page(query, operation, registry!())
  end

  defp recheck_page(query, operation, registry, cursor \\ "") do
    sources = Repo.all(from(e in query, where: e.business_key > ^cursor))

    with {:ok, _} <-
           recheck_sources(sources, operation, registry) do
      if length(sources) == @recheck_page do
        last = List.last(sources).business_key
        recheck_page(query, operation, registry, last)
      else
        {:ok, :checked}
      end
    end
  end

  @doc "本人关闭直接站内渠道时，仅复核已冻结的原去向。"
  def preference_closed_in_transaction(recipient, operation, previous_generation) do
    if enabled?(%Comment{thread: :post}) do
      sources =
        Repo.all(
          from(e in EventHub.Model.Event,
            where:
              e.type == "post_comment_noticed" and
                fragment("?->>'recipient_id' = ?", e.payload, ^Integer.to_string(recipient)) and
                fragment("?->>'enabled' = 'true'", e.payload) and
                fragment(
                  "?->>'generation' = ?",
                  e.payload,
                  ^Integer.to_string(previous_generation)
                ),
            order_by: [asc: e.business_key]
          )
        )

      recheck_sources(sources, operation, registry!())
    else
      {:ok, :outside}
    end
  end

  defp recheck_sources([], _, _), do: {:ok, []}

  defp recheck_sources(affected, operation, registry) do
    keys = Enum.map(affected, &Jason.encode!([&1.id, operation]))

    times =
      Repo.all(
        from(e in EventHub.Model.Event,
          where: e.type == "post_comment_notice_rechecked" and e.business_key in ^keys,
          select: {e.causation_id, e.occurred_at}
        )
      )
      |> Map.new()

    recipients =
      for source <- affected,
          not Map.has_key?(times, source.id),
          uniq: true,
          do: source.payload["recipient_id"]

    with {:ok, _} <- invalidate(Enum.sort(recipients)) do
      persist_rechecks(affected, operation, registry, times)
    end
  end

  defp invalidate([]), do: {:ok, :unchanged}

  defp invalidate(recipients) do
    locked =
      Repo.all(
        from(u in User,
          where: u.id in ^recipients,
          order_by: u.id,
          lock: "FOR NO KEY UPDATE SKIP LOCKED",
          select: u.id
        )
      )

    if locked == recipients do
      Messaging.invalidate_inbox_access_in_transaction(recipients, DateTime.utc_now())
    else
      {:error, :comment_inbox_busy}
    end
  end

  defp persist_rechecks(affected, operation, registry, times) do
    now = DateTime.utc_now(:second)

    Enum.reduce_while(affected, {:ok, []}, fn source, {:ok, events} ->
      recipient = source.payload["recipient_id"]

      payload = %{
        comment_id: source.payload["comment_id"],
        recipient_id: recipient,
        change_ref: operation,
        origin_ref: source.id
      }

      meta = %Meta{
        operation_ref: operation,
        occurred_at: Map.get(times, source.id, now),
        suboperation_ref: source.suboperation_ref,
        causation_id: source.id
      }

      case persist_delivery(
             registry,
             :post_comment_notice_rechecked,
             1,
             payload,
             meta
           ) do
        {:ok, event} -> {:cont, {:ok, [event | events]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "关闭原逻辑范围时只复核该实例的原收件人。"
  def closed(instances, operation) do
    if enabled?(%Comment{thread: :post}) do
      ids = Enum.map(instances, &Integer.to_string(&1.id))

      query =
        from(e in EventHub.Model.Event,
          where:
            e.type == "post_comment_noticed" and
              fragment("?->>'scope_ref' = ANY(?)", e.payload, type(^ids, {:array, :string})),
          order_by: [asc: e.business_key],
          limit: @recheck_page
        )

      recheck_page(query, operation, registry!())
    else
      {:ok, :outside}
    end
  end

  @doc "受权镜像编辑后复核原逻辑实例。关闭范围不重新认领。"
  def refresh_origin_in_transaction(comment, capture) do
    if enabled?(comment) do
      case source(comment.id, "post_comment_started") do
        nil -> {:ok, []}
        anchor -> refresh_origin(comment, capture, anchor.payload)
      end
    else
      {:ok, []}
    end
  end

  defp refresh_origin(comment, capture, anchor) do
    {:comment, _, scope, _} = capture.selection_key

    physical_id = anchor["physical_binding_id"]

    case Repo.get(BindingInstance, anchor["scope_ref"]) do
      %BindingInstance{} = instance
      when instance.article_id == comment.article_id and
             instance.physical_binding_id == physical_id ->
        if instance.closed_at || instance.id == scope.instance_id do
          {:ok, []}
        else
          original = %{
            instance_id: instance.id,
            community_id: instance.community_id,
            binding_id: instance.physical_binding_id
          }

          CMS.Mentions.refresh_comment_scope_in_transaction(capture, original)
        end

      _ ->
        {:error, :unverified_comment_source}
    end
  end

  @doc "在真实创建、回复或编辑命令中记住原范围，仅在公开时认领。"
  def register_in_transaction(comment, selection, operation_ref, type) do
    if enabled?(comment) do
      register(comment, selection.selection_key, operation_ref, type)
    else
      {:ok, :outside}
    end
  end

  @doc "审核事务完成后只复核原命令已登记的绑定，不按现存范围补开。"
  def finish_review(%{target: %Comment{} = comment}, operation) do
    if enabled?(comment) do
      with {:ok, _} <- NoticeReview.request(comment.article_id, comment.id, operation),
           {:ok, _} <-
             recheck_subscription_review(comment, operation),
           {:ok, _} <- release_if_started(comment, operation) do
        release_replies(comment, operation)
      end
    else
      {:ok, :outside}
    end
  end

  def finish_review(%{target: %Article{thread: :post} = article}, operation) do
    if enabled?(%Comment{thread: :post}) do
      with {:ok, _} <- NoticeReview.request(article.id, article.id, operation),
           {:ok, _} <- Subs.recheck_post_review_in_transaction(article.id, 0, operation) do
        release_pending(article, operation)
      end
    else
      {:ok, :outside}
    end
  end

  def finish_review(
        %{target: %Article{thread: :doc} = article, scope_key: "community:" <> ref},
        operation
      ) do
    case Integer.parse(ref) do
      {id, ""} when id > 0 -> recheck_docs_in_transaction([article.id], id, operation)
      _ -> {:error, :unverified_comment_source}
    end
  end

  def finish_review(%{target: %Article{thread: :doc} = article}, operation) do
    with {:ok, _} <- NoticeReview.request(article.id, article.id, operation) do
      release_pending(article, operation)
    end
  end

  def finish_review(%{target: %Article{thread: thread} = article, scope_key: key}, operation)
      when thread in [:blog, :changelog] do
    case key do
      "platform" ->
        recheck_article_in_transaction(article, :platform, operation)

      "community:" <> ref ->
        case Integer.parse(ref) do
          {id, ""} when id > 0 ->
            recheck_article_in_transaction(article, {:community, id}, operation)

          _ ->
            {:error, :unverified_comment_source}
        end

      _ ->
        {:error, :unverified_comment_source}
    end
  end

  def finish_review(_, _), do: {:ok, :outside}

  @doc "分页复核原文章评论，按本次生命周期变更影响的平台或原社区范围执行。"
  def recheck_article_in_transaction(%Article{thread: thread} = article, :platform, operation)
      when thread in [:blog, :changelog] do
    if enabled?(%Comment{thread: thread}) do
      with true <- Repo.in_transaction?(),
           {:ok, ^operation} <- Ecto.UUID.cast(operation),
           {:ok, _} <- NoticeReview.request(article.id, article.id, operation) do
        release_pending(article, operation)
      else
        {:error, _} = error -> error
        _ -> {:error, :unverified_comment_source}
      end
    else
      {:ok, :outside}
    end
  end

  def recheck_article_in_transaction(
        %Article{thread: thread} = article,
        {:community, community_id},
        operation
      )
      when thread in [:blog, :changelog] and is_integer(community_id) and community_id > 0 do
    if enabled?(%Comment{thread: thread}) do
      recheck_community([article.id], thread, community_id, operation)
    else
      {:ok, :outside}
    end
  end

  def recheck_article_in_transaction(_, _, _), do: {:error, :unverified_comment_source}

  @doc "复核指定原讨论社区内的 Doc 评论，关闭的逻辑范围仍可核销。"
  def recheck_docs_in_transaction([], _, _), do: {:ok, :outside}

  def recheck_docs_in_transaction(article_refs, community_id, operation)
      when is_list(article_refs) and is_integer(community_id) and community_id > 0 do
    recheck_community(article_refs, :doc, community_id, operation)
  end

  def recheck_docs_in_transaction(_, _, _), do: {:error, :unverified_comment_source}

  defp recheck_community(article_refs, thread, community_id, operation) do
    with true <- Repo.in_transaction?(),
         {:ok, ^operation} <- Ecto.UUID.cast(operation) do
      scope =
        from(binding in BindingInstance,
          where: binding.article_id in ^article_refs and binding.community_id == ^community_id,
          select: fragment("?::text", binding.id)
        )

      waiting =
        from(child in Comment,
          as: :child,
          where: child.article_id in ^article_refs and child.thread == ^thread
        )

      with {:ok, _} <- request_community_pages(article_refs, community_id, operation) do
        release_pending_page(waiting, operation, 0, scope)
      end
    else
      _ -> {:error, :unverified_comment_source}
    end
  end

  defp request_community_pages(refs, community_id, operation) do
    refs
    |> Enum.uniq()
    |> Enum.reduce_while({:ok, :checked}, fn article, result ->
      case NoticeReview.request_community(article, community_id, operation) do
        {:ok, _} -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # 首次可见在审核事务内冻结，逐页只取仍未认领的原始范围。
  defp release_replies(parent, operation) do
    candidates =
      from(link in CommentReply,
        join: child in Comment,
        on: child.id == link.comment_id,
        as: :child,
        where: link.reply_to_comment_id == ^parent.id and child.article_id == ^parent.article_id
      )

    release_pending_page(candidates, operation, 0)
  end

  defp release_pending(article, operation) do
    candidates =
      from(child in Comment,
        as: :child,
        where: child.article_id == ^article.id and child.thread == ^article.thread
      )

    release_pending_page(candidates, operation, 0)
  end

  defp release_pending_page(candidates, operation, after_id, scope \\ nil) do
    query =
      from([child: child] in candidates,
        join: anchor in EventHub.Model.Event,
        on:
          anchor.type == "post_comment_started" and
            fragment("?->>'comment_id' = CAST(? AS text)", anchor.payload, child.id),
        join: body in CommentBody,
        on: body.comment_id == child.id,
        left_join: opened in EventHub.Model.Event,
        on: opened.type == "post_comment_opened" and opened.business_key == anchor.business_key,
        left_join: edge in CMS.Model.Mentions.Relation,
        on:
          edge.source_comment_id == child.id and edge.comment_version == body.version and
            edge.reference_type == :inline_mention and not is_nil(edge.target_user_id) and
            edge.target_user_id != child.author_id and
            fragment(
              "?->>'scope_ref' = CAST(? AS text)",
              anchor.payload,
              edge.source_binding_ref
            ),
        left_join: receipt in CMS.Model.Mentions.Receipt,
        on: receipt.instance_id == edge.id,
        where: child.id > ^after_id,
        where: is_nil(opened.id) or (not is_nil(edge.id) and is_nil(receipt.instance_id)),
        distinct: true,
        order_by: [asc: child.id],
        limit: @recheck_page,
        select: {child, anchor}
      )

    query = restrict_release_scope(query, scope)
    rows = Repo.all(query)

    with {:ok, _} <-
           Enum.reduce_while(rows, {:ok, :checked}, fn {child, anchor}, _ ->
             case release(child, anchor, operation) do
               {:ok, _} -> {:cont, {:ok, :checked}}
               {:error, _} = error -> {:halt, error}
             end
           end) do
      if length(rows) == @recheck_page do
        {last, _} = List.last(rows)
        release_pending_page(candidates, operation, last.id, scope)
      else
        {:ok, :checked}
      end
    end
  end

  defp restrict_release_scope(query, nil), do: query

  defp restrict_release_scope(query, scope) do
    from([_, anchor] in query,
      where: fragment("?->>'scope_ref'", anchor.payload) in subquery(scope)
    )
  end

  defp release_if_started(comment, operation) do
    case source(comment.id, "post_comment_started") do
      nil -> {:ok, :outside}
      anchor -> release(comment, anchor, operation)
    end
  end

  defp release(comment, anchor, operation) do
    case Repo.get(BindingInstance, anchor.payload["scope_ref"]) do
      %BindingInstance{closed_at: nil} = instance ->
        body = Repo.get_by!(CommentBody, comment_id: comment.id)

        scope = %{
          instance_id: instance.id,
          community_id: instance.community_id,
          binding_id: instance.physical_binding_id
        }

        register(
          %{comment | body: body},
          {:comment, comment.id, scope, body.version},
          operation,
          :edit
        )

      _ ->
        {:ok, :closed}
    end
  end

  defp source(id, type) do
    Repo.get_by(EventHub.Model.Event, type: type, business_key: Jason.encode!([id]))
  end

  defp register(comment, key, operation_ref, type) do
    with true <- Repo.in_transaction?(),
         {:comment, id, scope, version} when id == comment.id <- key,
         %BindingInstance{closed_at: nil} = instance <-
           Repo.get(BindingInstance, scope.instance_id),
         true <-
           instance.article_id == comment.article_id and
             instance.physical_binding_id == scope.binding_id and
             instance.community_id == scope.community_id,
         {:ok, role} <- role(comment) do
      data =
        Map.merge(role, %{
          comment_id: comment.id,
          article_ref: comment.article_id,
          actor_id: comment.author_id,
          community_ref: instance.community_ref,
          scope_ref: instance.id,
          physical_binding_id: instance.physical_binding_id,
          selection_ref: version,
          body_hash: comment.body.body_hash
        })

      data =
        if comment.thread in @mention_only_threads do
          Map.put(data, :source_thread, Atom.to_string(comment.thread))
        else
          data
        end

      with {:ok, started} <- anchor(data, operation_ref, comment.inserted_at, type) do
        cond do
          started && visible?(comment, instance) ->
            open(data, key, operation_ref, comment.inserted_at, type)

          started && comment.thread == :post && data.role == "comment" ->
            open_private(comment, instance, data, key, operation_ref, type)

          true ->
            {:ok, :held}
        end
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :unverified_comment_source}
    end
  end

  defp anchor(data, operation, occurred_at, :comment) do
    marker(
      :post_comment_started,
      Map.take(data, @anchor ++ [:source_thread]),
      operation,
      occurred_at
    )
  end

  defp anchor(data, _, _, :edit) do
    case source(data.comment_id, "post_comment_started") do
      nil ->
        {:ok, nil}

      original ->
        expected =
          Map.new(Map.take(data, @anchor ++ [:source_thread]), fn {key, value} ->
            {to_string(key), value}
          end)

        stable = ~w(comment_id article_ref actor_id source_thread)

        cond do
          original.payload == expected ->
            {:ok, original}

          Map.take(original.payload, stable) == Map.take(expected, stable) and
              original.payload["scope_ref"] != data.scope_ref ->
            # 其他镜像的编辑已经核验自身绑定，不能替代原发生范围。
            {:ok, nil}

          true ->
            {:error, :unverified_comment_source}
        end
    end
  end

  defp open_private(comment, instance, data, key, operation, type) do
    time = if type == :comment, do: comment.inserted_at, else: DateTime.utc_now(:second)

    with true <- GroupherServer.Subs.resource_enabled?(),
         nil <- source(comment.id, "post_comment_opened"),
         %CMS.Model.PostPublication{private_boundary: boundary} when is_integer(boundary) <-
           Repo.get_by(CMS.Model.PostPublication, scope_ref: instance.id),
         %CMS.Model.Community{user_id: owner} <-
           Repo.get(CMS.Model.Community, instance.community_id),
         %GroupherServer.Accounts.Model.User{} = viewer <-
           Repo.get(GroupherServer.Accounts.Model.User, owner),
         true <- visible?(comment, instance, viewer),
         false <-
           Repo.exists?(
             from(b in CMS.Model.ArticleReviewBlock,
               where: b.article_id == ^instance.article_id and is_nil(b.resolved_at),
               where: is_nil(b.community_id) or b.community_id == ^instance.community_id
             )
           ),
         false <-
           Repo.exists?(
             from(b in CMS.Model.CommentReviewBlock,
               where: b.comment_id == ^comment.id and is_nil(b.resolved_at)
             )
           ),
         {:ok, opened} <-
           marker(
             :post_comment_opened,
             Map.take(data, @anchor ++ [:selection_ref, :body_hash]),
             operation,
             time
           ),
         {:ok, _} <- register_subscription(opened, data),
         {:ok, current} <-
           CMS.Communities.PrivateMembers.boundary_in_transaction(instance.community_id) do
      data = Map.merge(data, %{private_boundary: current, community_id: instance.community_id})
      attach(data, key, operation, :comment, Integer.to_string(data.comment_id), time)
    else
      {:error, _} = error -> error
      _ -> {:ok, :held}
    end
  end

  defp visible?(comment, instance, viewer \\ nil) do
    context =
      CMS.Gate.Context.Scope.Comment.for_thread(comment.thread,
        community_id: instance.community_id
      )

    query = CMS.Gate.scope(Comment, viewer, :read, context)
    ids = Enum.uniq([comment.id, comment.reply_to_comment_id] -- [nil])

    visible =
      Repo.all(
        from(c in query,
          join: lifecycle in CMS.Model.CommentLifecycle,
          on: lifecycle.comment_id == c.id and lifecycle.state == :visible,
          where: c.id in ^ids,
          select: c.id
        )
      )

    community =
      Repo.get!(CMS.Model.Community, instance.community_id) |> Repo.preload(:dashboard)

    Enum.sort(visible) == Enum.sort(ids) and
      CMS.Communities.Enable.allow_thread(community, comment.thread) == {:ok, comment.thread}
  end

  @doc "原事务登记事实，再按原路由决定是否唤醒 Outbox。"
  def persist_delivery(registry, type, version, data, meta) do
    with {:ok, event} <- EventHub.persist(registry, type, version, data, meta),
         {:ok, _} <- CMS.Comments.NoticeOutbox.handoff(event) do
      {:ok, event}
    end
  end

  defp marker(type, data, operation, time) do
    meta = %Meta{
      operation_ref: operation,
      occurred_at: time,
      suboperation_ref: Integer.to_string(data.scope_ref)
    }

    registry = registry!()

    with {:ok, event} <- EventHub.persist(registry, type, 1, data, meta),
         {:ok, _} <- CMS.Comments.NoticeOutbox.handoff_marker(registry, event) do
      {:ok, event}
    end
  end

  defp open(data, key, operation, created_at, type) do
    case source(data.comment_id, "post_comment_opened") do
      nil ->
        time =
          if type == :comment do
            created_at
          else
            DateTime.utc_now(:second)
          end

        with {:ok, opened} <-
               marker(
                 :post_comment_opened,
                 Map.take(data, @anchor ++ [:selection_ref, :body_hash, :source_thread]),
                 operation,
                 time
               ),
             {:ok, _} <- register_subscription(opened, data) do
          attach(data, key, operation, :comment, Integer.to_string(data.comment_id), time)
        end

      marker ->
        if applied_selection?(data, marker) do
          {:ok, :existing}
        else
          attach(data, key, operation, :edit, Ecto.UUID.generate(), DateTime.utc_now(:second))
        end
    end
  end

  defp register_subscription(_, %{source_thread: source}) when source in @mention_only_sources do
    {:ok, :outside}
  end

  defp register_subscription(opened, data) do
    CMS.Comments.ResourceSubscription.register(opened, data)
  end

  # 审核解除只唤醒同一版本的原发生，不能把已认领实例再归给编辑。
  defp applied_selection?(data, marker) do
    marker.payload["selection_ref"] == data.selection_ref or
      Repo.exists?(
        from(r in CMS.Model.Mentions.Receipt,
          where:
            r.source_type == :comment and r.source_ref == ^Integer.to_string(data.comment_id) and
              r.scope_type == :binding and r.scope_ref == ^data.scope_ref and
              r.selection_ref == ^Integer.to_string(data.selection_ref)
        )
      )
  end

  defp attach(data, key, operation, type, ref, time) do
    fact = %{
      target_type: :comment,
      target_ref: data.comment_id,
      scope_type: :binding,
      scope_ref: data.scope_ref,
      occurrence_type: type,
      occurrence_ref: ref,
      selection_ref: data.selection_ref,
      occurred_at: time,
      operation_ref: operation
    }

    with {:ok, receipts} <- CMS.Mentions.attach_occurrence_in_transaction(key, fact) do
      persist(Map.put(data, :occurrence_ref, ref), receipts, operation, time, type)
    end
  end

  defp persist(data, receipts, operation_ref, occurred_at, type) do
    by_user = Map.new(receipts, &{&1.recipient_id, &1.instance_id})

    direct =
      if type == :comment and source_thread(data) == :post, do: [data.role_recipient], else: []

    recipients =
      (direct ++ Map.keys(by_user))
      |> Enum.uniq()
      |> Enum.reject(&(&1 == data.actor_id))
      |> Enum.sort()

    with {:ok, audience} <- audience(data, recipients),
         recipients = Enum.filter(recipients, &Map.has_key?(audience, &1)),
         {:ok, channels} <- Messaging.comment_channels_in_transaction(recipients) do
      Enum.reduce_while(recipients, {:ok, []}, fn recipient, {:ok, events} ->
        payload =
          data
          |> Map.drop([:community_id, :private_boundary])
          |> Map.put(:recipient_id, recipient)
          |> Map.merge(channels[recipient])
          |> Map.merge(audience[recipient])

        payload =
          if Map.has_key?(by_user, recipient) do
            Map.put(payload, :relation_ref, by_user[recipient])
          else
            payload
          end

        meta = %Meta{
          operation_ref: operation_ref,
          occurred_at: occurred_at,
          suboperation_ref: "#{data.scope_ref}:#{recipient}"
        }

        key = {:comment, payload.occurrence_ref, payload.scope_ref}

        with {:ok, _} <- Messaging.freeze_email_source_in_transaction(recipient, key),
             {:ok, event} <-
               persist_delivery(registry!(), :post_comment_noticed, 1, payload, meta) do
          {:cont, {:ok, [event | events]}}
        else
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp audience(%{private_boundary: boundary, community_id: id}, recipients) do
    with {:ok, proofs} <- CMS.Articles.MentionAudience.publication(id, boundary, recipients) do
      {:ok, Map.filter(proofs, fn {_, proof} -> is_integer(proof.private_member_id) end)}
    end
  end

  defp audience(_, recipients), do: {:ok, Map.new(recipients, &{&1, %{}})}
end
