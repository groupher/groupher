defmodule GroupherServer.CMS.Tickets.NoticeFact do
  @moduledoc """
  真实 Ticket 业务事务内冻结每位收件人的原来源资格，隔离装配只接受已确认原事件。

      Ticket command -> NoticeFact -> isolated EventHub
  """

  use GroupherServer.EventHub, test_only: true
  alias GroupherServer.{CMS, EventHub}

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @identity [:scope_ref, :action, :occurrence_ref, :recipient_id]
  @proof [:ticket_ref, :community_ref, :actor_id, :activity_ref, :sequence, :basis]

  event(:ticket_noticed,
    required: @identity ++ @proof,
    identity: @identity,
    compare: @proof,
    validator: :valid?,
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
    EventHub.assemble_isolated!(
      [__MODULE__, CMS.Tickets.NoticeDelivery],
      [ticket_notice: :runner],
      [],
      %{instance: "meh-07", build: "ticket-v1"}
    )
  end

  @doc "只在测试构建显式开启。"
  def enabled? do
    @test_build and Application.get_env(:groupher_server, :ticket_notice_joint, false)
  end

  @doc false
  def valid?(data) do
    Enum.all?([data.scope_ref, data.recipient_id, data.actor_id, data.sequence], &positive?/1) and
      data.actor_id != data.recipient_id and
      data.action in ["published", "work_status_changed", "ticket_update"] and
      Enum.all?([data.ticket_ref, data.occurrence_ref, data.activity_ref], &uuid?/1) and
      is_binary(data.community_ref) and data.community_ref != "" and valid_basis?(data.basis)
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
        roles == Enum.sort(Enum.uniq(roles)) and value == Jason.encode!(roles) and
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

  if @test_build do
    import Ecto.Query
    alias GroupherServer.Repo
    alias CMS.Tickets.NoticeAuthority
    alias CMS.Model.{BindingInstance, TicketState}
    alias EventHub.Meta

    @doc "仅对原公开发生认领真实角色名单。"
    def capture(community, %TicketState{type: :user} = state, source, actor, operation) do
      with true <- Repo.in_transaction?(),
           {:ok, original} <- NoticeAuthority.original(source, actor, operation),
           true <- original.ticket_ref == state.article_id,
           {:ok, scope} <- NoticeAuthority.ticket_scope(state.article_id, community, nil) do
        case scope do
          :unavailable -> {:ok, :suppressed}
          %BindingInstance{} -> freeze(community, scope, original, operation)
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
          payload =
            original
            |> Map.delete(:occurred_at)
            |> Map.merge(%{
              recipient_id: recipient,
              scope_ref: scope.id,
              community_ref: scope.community_ref,
              basis: Jason.encode!(Enum.sort(Enum.uniq(roles[recipient])))
            })

          meta = %Meta{
            operation_ref: operation,
            occurred_at: original.occurred_at,
            suboperation_ref: "#{scope.id}:#{recipient}"
          }

          case EventHub.persist(registry!(), :ticket_noticed, 1, payload, meta) do
            {:ok, _} -> {:cont, {:ok, :pass}}
            {:error, _} = error -> {:halt, error}
          end
        end)
      end
    end

    @doc "评论公开资格变化只唤醒同一 Post 已登记的本人去向。"
    def participant_changed(%CMS.Model.Comment{thread: :post} = comment, previous, operation)
        when not is_nil(previous) do
      if enabled?() do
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

        recheck_page(events, operation, "")
      else
        {:ok, :outside}
      end
    end

    def participant_changed(_, _, _), do: {:ok, :outside}

    @doc "重新核验同一 Ticket 的已有发生。"
    def recheck(ticket_ref, operation) do
      if enabled?() do
        events =
          from(e in EventHub.Model.Event,
            where:
              e.type == "ticket_noticed" and
                fragment("?->>'ticket_ref' = ?", e.payload, ^ticket_ref),
            order_by: [asc: e.business_key],
            limit: 50
          )

        recheck_page(events, operation, "")
      else
        {:ok, :outside}
      end
    end

    defp recheck_page(query, operation, cursor) do
      rows = Repo.all(from(e in query, where: e.business_key > ^cursor))
      time = DateTime.utc_now(:second)

      result =
        Enum.reduce_while(rows, {:ok, :pass}, fn event, _ ->
          payload = %{
            origin_ref: event.id,
            change_ref: operation,
            recipient_id: event.payload["recipient_id"]
          }

          meta = %Meta{
            operation_ref: operation,
            occurred_at: time,
            causation_id: event.id,
            suboperation_ref: event.suboperation_ref
          }

          case EventHub.persist(registry!(), :ticket_notice_rechecked, 1, payload, meta) do
            {:ok, _} -> {:cont, {:ok, :pass}}
            {:error, _} = error -> {:halt, error}
          end
        end)

      case result do
        {:ok, _} when length(rows) == 50 ->
          recheck_page(query, operation, List.last(rows).business_key)

        other ->
          other
      end
    end
  else
    def capture(_, _, _, _, _), do: {:ok, :outside}
    def participant_changed(_, _, _), do: {:ok, :outside}
    def recheck(_, _), do: {:ok, :outside}
  end
end
