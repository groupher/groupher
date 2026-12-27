defmodule GroupherServer.Subs.MatchRechecks do
  @moduledoc """
  隔离装配中的主动撤权。原命令只登记重查，监听器按原事实复核并撤销单条依据。

      区间或范围终止 -> EventHub -> 原 Match 和 P1 -> 站内撤销
  """
  use GroupherServer.EventHub, key: :isolated_subs_recheck, isolated: true, test_only: true

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Subs}
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias Subs.Model.Match
  alias Subs.Persist.Matches

  @test_build Application.compile_env(:groupher_server, :env) == :test

  event(:subs_match_recheck,
    required: [:match_ref, :change_ref],
    identity: [:match_ref, :change_ref],
    compare: [],
    validator: :valid?,
    require_suboperation: true
  )

  listen([:subs_match_recheck])

  @doc "暂停和取消终止原关系的未结资格，恢复不补发。"
  def choice_changed(%{action: action, subscription_id: id}, operation_ref)
      when action in [:pause, :cancel] do
    enqueue(from(m in Match, where: m.subscription_id == ^id), operation_ref)
  end

  def choice_changed(_, _), do: {:ok, :unchanged}

  @doc "模块关闭只定位本次启用期内的原依据。"
  def module_changed(
        %{post_enabled_from_boundary: start} = original,
        %{post_enabled_from_boundary: nil},
        operation_ref
      )
      when is_integer(start) do
    query =
      from(m in Match,
        where:
          m.community_ref == ^original.community_ref and
            m.post_generation == ^original.post_generation
      )

    enqueue(query, operation_ref)
  end

  def module_changed(_, _, _), do: {:ok, :unchanged}

  @doc "只按本次关闭的逻辑实例定位，迁回不沿用物理行。"
  def closed_bindings(instances, operation_ref) do
    ids = Enum.map(instances, & &1.id)
    enqueue(from(m in Match, where: m.scope_ref in ^ids), operation_ref)
  end

  defp enabled? do
    @test_build and Application.get_env(:groupher_server, :post_publication_joint, false)
  end

  defp enqueue(query, operation_ref) do
    if enabled?() do
      registry = PostPublicationJoint.registry!()
      time = DateTime.utc_now(:second)

      query
      |> order_by([m], m.match_ref)
      |> select([m], {m.match_ref, m.source_event_id})
      |> Repo.all()
      |> Enum.reduce_while({:ok, :registered}, fn {ref, source_id}, result ->
        meta = %EventHub.Meta{
          operation_ref: operation_ref,
          suboperation_ref: ref,
          causation_id: source_id,
          occurred_at: time
        }

        case EventHub.persist(
               registry,
               :subs_match_recheck,
               1,
               %{match_ref: ref, change_ref: operation_ref},
               meta
             ) do
          {:ok, _} -> {:cont, result}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      {:ok, :disabled}
    end
  end

  @doc false
  def valid?(payload) do
    Enum.all?([payload.match_ref, payload.change_ref], fn ref ->
      is_binary(ref) and Ecto.UUID.cast(ref) == {:ok, ref}
    end)
  end

  @doc false
  @impl true
  def handle(event, _) do
    if enabled?() and Repo.in_transaction?() do
      recheck(event)
    else
      {:error, {:failed, :subs_recheck_disabled}}
    end
  end

  defp recheck(%{payload: payload, meta: meta}) do
    with %Match{} = match <- Repo.get(Match, payload.match_ref),
         true <-
           meta.operation_ref == payload.change_ref and meta.suboperation_ref == match.match_ref and
             meta.causation_id == match.source_event_id,
         {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             match.source_event_id,
             :post_first_visible,
             1
           ),
         {:ok, evidence} <- PostPublicationScan.locked_evidence(root),
         {:ok, :terminated} <- verify(match, evidence),
         {:ok, _} <- withdraw(match, evidence.fact) do
      {:ok, :completed}
    else
      false ->
        {:error, {:failed, :match_conflict}}

      {:error, reason} when reason in [:match_conflict, :post_scan_conflict] ->
        {:error, {:failed, reason}}

      {:ok, :eligible} ->
        {:ok, :completed}

      _ ->
        {:error, {:retry, :subs_recheck_source_unavailable}}
    end
  end

  defp verify(match, %{fact: fact, status: :terminated}) do
    with {:ok, :verified} <- Matches.verify_origin(match, fact), do: {:ok, :terminated}
  end

  defp verify(match, %{fact: fact, status: status, domain: {:ok, domains}})
       when status in [:public, :unavailable] do
    Matches.verify_delivery(match, fact, Map.fetch!(domains, fact.community_ref))
  end

  defp verify(_, _), do: {:error, :unverified_domain}

  defp withdraw(match, fact) do
    event = %{
      recipient_id: match.recipient_id,
      actor_id: fact.author_id,
      scope: {:binding, fact.scope_ref},
      occurred_at: fact.occurred_at,
      target_ref: fact.target_ref,
      source: {:publication, fact.occurrence_ref, %{}},
      proof: :subscription_withdrawn
    }

    Messaging.withdraw_isolated_post_subscription_in_transaction(event, match.match_ref)
  end
end
