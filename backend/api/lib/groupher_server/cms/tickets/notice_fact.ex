defmodule GroupherServer.CMS.Tickets.NoticeFact do
  @moduledoc """
  真实 Ticket 业务事务内冻结每位收件人的原来源资格，隔离装配只接受已确认原事件。

      Ticket command -> NoticeFact -> isolated EventHub
  """

  use GroupherServer.EventHub
  alias GroupherServer.{CMS, EventHub, Jobs}

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @identity [:scope_ref, :action, :occurrence_ref, :recipient_id]
  @page_size 96
  @outbox_route "原事务已登记 Ticket Outbox"
  @proof [
    :ticket_ref,
    :community_ref,
    :actor_id,
    :activity_ref,
    :sequence,
    :basis,
    :basis_count,
    :basis_digest
  ]

  event(:ticket_noticed,
    required: @identity ++ @proof,
    identity: @identity,
    compare: @proof,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  event(:ticket_notice_basis,
    required: [:origin_ref, :page, :recipient_id, :basis],
    identity: [:origin_ref, :page],
    compare: [:recipient_id, :basis],
    validator: :valid_page?,
    require_suboperation: true,
    retention: :retain
  )

  event(:ticket_notice_rechecked,
    required: [:origin_ref, :change_ref, :recipient_id],
    identity: [:origin_ref, :change_ref],
    compare: [:recipient_id],
    validator: :valid_change?,
    require_suboperation: true,
    retention: :retain
  )

  @doc "隔离路由独立于现役通知及其他来源。"
  def registry! do
    case EventHub.live_registry(:ticket_notice) do
      {:ok, registry} -> registry
      {:error, :event_hub_disabled} -> inactive_registry!()
      {:error, reason} -> raise ArgumentError, "ticket notice registry unavailable: #{reason}"
    end
  end

  if @test_build do
    defp inactive_registry! do
      if Application.get_env(:groupher_server, :ticket_notice_joint, false) do
        EventHub.assemble_fixture!(
          [__MODULE__, CMS.Tickets.NoticeDelivery],
          [ticket_notice: :runner],
          [ticket_notice_basis: "原收件人的角色凭据分页"],
          [],
          %{instance: "meh-07", build: "ticket-v2"}
        )
      else
        EventHub.ticket_outbox!()
      end
    end
  else
    defp inactive_registry!, do: EventHub.ticket_outbox!()
  end

  @doc false
  def valid?(data) do
    Enum.all?([data.scope_ref, data.recipient_id, data.actor_id, data.sequence], &positive?/1) and
      data.actor_id != data.recipient_id and
      data.action in ["published", "work_status_changed", "ticket_update"] and
      Enum.all?([data.ticket_ref, data.occurrence_ref, data.activity_ref], &uuid?/1) and
      is_binary(data.community_ref) and data.community_ref != "" and
      positive?(data.basis_count) and is_binary(data.basis_digest) and
      byte_size(data.basis_digest) == 64 and valid_basis?(data.basis)
  end

  @doc false
  def valid_page?(data) do
    uuid?(data.origin_ref) and positive?(data.page) and data.page > 1 and
      positive?(data.recipient_id) and valid_basis?(data.basis)
  end

  @doc false
  def valid_change?(data) do
    positive?(data.recipient_id) and uuid?(data.origin_ref) and uuid?(data.change_ref)
  end

  defp positive?(id), do: is_integer(id) and id in 1..9_223_372_036_854_775_807
  defp uuid?(value), do: is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}

  defp valid_basis?(value) do
    case Jason.decode(value) do
      {:ok, [_ | _] = roles} ->
        length(roles) <= @page_size and roles == Enum.sort(Enum.uniq(roles)) and
          value == Jason.encode!(roles) and
          Enum.all?(roles, &valid_role?/1)

      _ ->
        false
    end
  end

  defp valid_role?([post, link, scope, "author"]) do
    uuid?(post) and uuid?(link) and positive?(scope)
  end

  defp valid_role?([post, link, scope, "comment", id]) do
    uuid?(post) and uuid?(link) and positive?(scope) and positive?(id)
  end

  defp valid_role?(_), do: false

  @doc "判断原名单是否需要额外页。"
  def paged?(data), do: data.basis_count > @page_size

  @doc "按冻结顺序完整分页，单页在 EventHub 字节上限内。"
  def pages(roles) when is_list(roles) and roles != [] do
    sorted = Enum.sort(Enum.uniq(roles))
    pages = Enum.chunk_every(sorted, @page_size) |> Enum.map(&Jason.encode!/1)

    if Enum.all?(pages, &valid_basis?/1) do
      {:ok, %{pages: pages, count: length(sorted), digest: digest(sorted)}}
    else
      {:error, :invalid_ticket_notice}
    end
  end

  defp digest(roles) do
    :crypto.hash(:sha256, Jason.encode!(roles)) |> Base.encode16(case: :lower)
  end

  import Ecto.Query
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Tickets.NoticeAuthority
  alias CMS.Model.{BindingInstance, TicketState}
  alias EventHub.Meta

  @doc "原事务冻结订阅活动，公开发生另认领真实角色名单。"
  def capture(community, %TicketState{type: :user} = state, source, actor, operation) do
    with true <- Repo.in_transaction?(),
         {:ok, original} <- NoticeAuthority.original(source, actor, operation),
         true <- original.ticket_ref == state.article_id,
         {:ok, boundary} <- CMS.Communities.PrivateMembers.boundary_in_transaction(community.id),
         viewer = if(boundary, do: actor),
         {:ok, scope} <-
           NoticeAuthority.subscription_binding(state.article_id, community, viewer, boundary) do
      case scope do
        :unavailable ->
          {:ok, :suppressed}

        %BindingInstance{} when not is_nil(boundary) ->
          GroupherServer.Subs.register_ticket_resource_in_transaction(original, scope, operation)

        %BindingInstance{} ->
          with {:ok, _} <-
                 GroupherServer.Subs.register_ticket_resource_in_transaction(
                   original,
                   scope,
                   operation
                 ),
               {:ok, _} <- freeze(community, scope, original, operation) do
            wake_live(operation)
          end
      end
    else
      false -> {:error, :invalid_ticket_notice}
      {:error, _} = error -> error
    end
  end

  def capture(_, _, _, _, _), do: {:ok, :outside}

  defp freeze(community, scope, original, operation) do
    with {:ok, roles} <- NoticeAuthority.roles(original.ticket_ref, community, nil) do
      recipients = roles |> Map.keys() |> Enum.reject(&(&1 == original.actor_id)) |> Enum.sort()

      Enum.reduce_while(recipients, {:ok, :pass}, fn recipient, _ ->
        with {:ok, %{pages: [first | rest], count: count, digest: digest}} <-
               pages(roles[recipient]),
             payload =
               original
               |> Map.delete(:occurred_at)
               |> Map.merge(%{
                 recipient_id: recipient,
                 scope_ref: scope.id,
                 community_ref: scope.community_ref,
                 basis: first,
                 basis_count: count,
                 basis_digest: digest
               }),
             meta = %Meta{
               operation_ref: operation,
               occurred_at: original.occurred_at,
               suboperation_ref: "#{scope.id}:#{recipient}"
             },
             {:ok, event} <- EventHub.persist(registry!(), :ticket_noticed, 1, payload, meta),
             {:ok, _} <- persist_pages(event, rest),
             {:ok, _} <- handoff(event, original.ticket_ref) do
          {:cont, {:ok, :pass}}
        else
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp persist_pages(source, pages) do
    pages
    |> Enum.with_index(2)
    |> Enum.reduce_while({:ok, :pass}, fn {basis, page}, _ ->
      payload = %{
        origin_ref: source.id,
        page: page,
        recipient_id: source.payload.recipient_id,
        basis: basis
      }

      meta = %{source.meta | causation_id: source.id}

      case EventHub.persist(registry!(), :ticket_notice_basis, 1, payload, meta) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "按真实来源键读取全量角色，缺页待查，冲突拒绝。"
  def audience(data, meta) do
    key = Jason.encode!(Enum.map(@identity, &Map.fetch!(data, &1)))

    with %EventHub.Model.Event{} = stored <-
           Repo.get_by(EventHub.Model.Event, type: "ticket_noticed", business_key: key),
         {:ok, original} <- EventHub.source_event(registry!(), stored.id, :ticket_noticed, 1),
         true <- original.payload == data and original.meta == meta,
         {:ok, roles} <- read_pages(original) do
      {:ok, roles}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_ticket_notice}
    end
  end

  @doc "仅供已核验的原事件批次使用，单页也核对完整数量和摘要。"
  def audience_for_verified_event(%EventHub.Event{type: :ticket_noticed} = event) do
    read_pages(event)
  end

  defp read_pages(original) do
    data = original.payload
    first = Jason.decode!(data.basis)

    if data.basis_count <= @page_size do
      finish_roles(data, first)
    else
      records =
        Repo.all(
          from(e in EventHub.Model.Event,
            where: e.type == "ticket_notice_basis" and e.causation_id == ^original.id,
            order_by: [asc: e.business_key]
          )
        )

      count = div(data.basis_count - 1, @page_size)

      if length(records) == count do
        with {:ok, rest} <- verified_pages(records, original) do
          finish_roles(data, first ++ rest)
        end
      else
        {:error, :ticket_notice_pending}
      end
    end
  end

  defp verified_pages(records, original) do
    records
    |> Enum.sort_by(& &1.payload["page"])
    |> Enum.with_index(2)
    |> Enum.reduce_while({:ok, []}, fn {record, page}, {:ok, chunks} ->
      with {:ok, event} <-
             EventHub.source_event(registry!(), record.id, :ticket_notice_basis, 1),
           true <-
             event.payload.page == page and event.payload.origin_ref == original.id and
               event.payload.recipient_id == original.payload.recipient_id and
               event.meta == %{original.meta | causation_id: original.id} do
        {:cont, {:ok, [Jason.decode!(event.payload.basis) | chunks]}}
      else
        _ -> {:halt, {:error, :invalid_ticket_notice}}
      end
    end)
    |> case do
      {:ok, chunks} -> {:ok, Enum.concat(Enum.reverse(chunks))}
      error -> error
    end
  end

  defp finish_roles(data, roles) do
    if length(roles) == data.basis_count and roles == Enum.sort(Enum.uniq(roles)) and
         digest(roles) == data.basis_digest do
      {:ok, roles}
    else
      {:error, :invalid_ticket_notice}
    end
  end

  @doc "评论公开资格变化只唤醒同一 Post 已登记的本人去向。"
  def participant_changed(%CMS.Model.Comment{thread: :post} = comment, previous, operation)
      when not is_nil(previous) do
    if Repo.in_transaction?() do
      events =
        from(e in EventHub.Model.Event,
          join: s in CMS.Tickets.Model.Source,
          on:
            s.type == :post and s.post_id == ^comment.article_id and
              fragment("?->>'ticket_ref' = CAST(? AS text)", e.payload, s.ticket_id),
          where:
            e.type == "ticket_noticed" and
              fragment(
                "?->>'recipient_id' = ?",
                e.payload,
                ^Integer.to_string(comment.author_id)
              ),
          order_by: [asc: e.business_key],
          limit: 50
        )

      recheck_recipients(events, operation)
    else
      {:ok, :outside}
    end
  end

  def participant_changed(_, _, _), do: {:ok, :outside}

  @doc "重新核验同一 Ticket 的已有发生。"
  def recheck(ticket_ref, operation) do
    if Repo.in_transaction?() do
      events =
        from(e in EventHub.Model.Event,
          where:
            e.type == "ticket_noticed" and
              fragment("?->>'ticket_ref' = ?", e.payload, ^ticket_ref),
          order_by: [asc: e.business_key],
          limit: 50
        )

      recheck_recipients(events, operation)
    else
      {:ok, :outside}
    end
  end

  defp recheck_recipients(events, operation) do
    all_sources = events |> exclude(:order_by) |> exclude(:limit)

    recipients =
      Repo.all(
        from(e in all_sources,
          distinct: true,
          select: fragment("CAST(?->>'recipient_id' AS bigint)", e.payload)
        )
      )
      |> Enum.sort()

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
      with {:ok, _} <- recheck_page(events, operation, "", DateTime.utc_now(:second)) do
        wake_live(operation)
      end
    else
      {:error, :ticket_notice_pending}
    end
  end

  @doc "确认来源保留了 Ticket Outbox 传输标记。"
  def outbox_routes?(%{"unused_reason" => @outbox_route}), do: true
  def outbox_routes?(_), do: false

  defp handoff(event, ticket_ref) do
    case Repo.get(EventHub.Model.Event, event.id) do
      %{expected_routes: %{"unused_reason" => @outbox_route}} ->
        CMS.Tickets.Effects.Notifications.enqueue_notice_delivery(event, ticket_ref)

      %{expected_routes: %{"listeners" => %{"ticket_notice" => _}}} ->
        {:ok, :pass}

      _ ->
        {:error, :invalid_ticket_notice_route}
    end
  end

  defp wake_live(operation) do
    case EventHub.live_registry(:ticket_notice) do
      {:ok, _} -> Jobs.event_hub_wake(operation)
      {:error, :event_hub_disabled} -> {:ok, :pass}
      {:error, _} = error -> error
    end
  end

  defp invalidate([]), do: {:ok, :unchanged}

  defp invalidate(recipients) do
    Messaging.invalidate_inbox_access_in_transaction(recipients, DateTime.utc_now())
  end

  defp recheck_page(query, operation, cursor, time) do
    rows = Repo.all(from(e in query, where: e.business_key > ^cursor))
    original_times = recheck_times(rows, operation)

    changed =
      for event <- rows,
          not Map.has_key?(original_times, event.id),
          do: event.payload["recipient_id"]

    result =
      with {:ok, _} <- invalidate(Enum.uniq(changed)) do
        Enum.reduce_while(rows, {:ok, :pass}, fn event, _ ->
          payload = %{
            origin_ref: event.id,
            change_ref: operation,
            recipient_id: event.payload["recipient_id"]
          }

          meta = %Meta{
            operation_ref: operation,
            occurred_at: Map.get(original_times, event.id, time),
            causation_id: event.id,
            suboperation_ref: event.suboperation_ref
          }

          with {:ok, persisted} <-
                 EventHub.persist(registry!(), :ticket_notice_rechecked, 1, payload, meta),
               {:ok, _} <- handoff(persisted, event.payload["ticket_ref"]) do
            {:cont, {:ok, :pass}}
          else
            {:error, _} = error -> {:halt, error}
          end
        end)
      end

    case result do
      {:ok, _} when length(rows) == 50 ->
        recheck_page(query, operation, List.last(rows).business_key, time)

      other ->
        other
    end
  end

  # 同一变更既可能刷新 Ticket 来源，也可能更新参与者资格。
  # 以原事件与变更组成的唯一键批量取回首次登记时间，避免跨秒冲突。
  defp recheck_times([], _operation), do: %{}

  defp recheck_times(rows, operation) do
    keys = Enum.map(rows, &Jason.encode!([&1.id, operation]))

    Repo.all(
      from(e in EventHub.Model.Event,
        where: e.type == "ticket_notice_rechecked" and e.business_key in ^keys,
        select: {e.causation_id, e.occurred_at}
      )
    )
    |> Map.new()
  end
end
