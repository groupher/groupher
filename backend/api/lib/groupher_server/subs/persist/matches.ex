defmodule GroupherServer.Subs.Persist.Matches do
  @moduledoc """
  在调用者已核验公开来源的事务内，固定站内命中并登记首次 EventHub 交接。

      原事实 -> 域锁与本人区间 -> Match + EventHub
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, EventHub, Repo, Subs}
  alias Accounts.Model.User
  alias EventHub.Meta
  alias Subs.Model.Match

  @origin_fields ~w(community_ref recipient_id condition_id scope_ref target_ref occurrence_ref
                    selection_ref source_event_id operation_ref occurred_at rule_boundary post_generation)a
  @key ~w(condition_id scope_ref occurrence_ref)a
  @event_payload ~w(match_ref recipient_id scope_ref occurrence_ref target_ref)a

  @delivery_fields ~w(subscription_id condition_id active_period channel_generation
                      condition_start channel_start post_generation)a

  @doc "以交接元数据核验持久化 Match；不接受替换原来源的重建事实。"
  def source(%EventHub.Event{type: :subs_match_created, payload: payload, meta: meta}) do
    with %Match{authorization_type: :public_post} = match <- Repo.get(Match, payload.match_ref),
         true <- Map.take(match, @event_payload) == payload,
         true <- event_meta(match) == meta do
      {:ok, match}
    else
      nil -> {:error, :match_unavailable}
      _ -> {:error, :match_conflict}
    end
  end

  @doc "核对原发生与 Match 的不可变字段，终止时也必须通过。"
  def verify_origin(%Match{authorization_type: :public_post} = match, fact) do
    original_fields = @origin_fields -- [:recipient_id, :condition_id, :source_event_id]

    with true <- Map.take(match, original_fields) == Map.take(fact, original_fields),
         true <- match.post_enabled_from_boundary == fact.post_enabled_from_boundary do
      {:ok, :verified}
    else
      false -> {:error, :match_conflict}
    end
  end

  def verify_origin(%Match{}, _), do: {:error, :match_conflict}

  @doc "在已锁定的 CMS 原范围及规则域内复核本人原站内资格。"
  def verify_delivery(%Match{} = match, fact, domain) do
    with {:ok, :verified} <- verify_origin(match, fact),
         {:ok, current} <- Subs.Query.current(match.community_ref, match.recipient_id) do
      if Subs.Membership.verify(match, fact) == {:ok, :eligible} and
           current_domain?(fact, domain) and is_map(current) and
           Map.take(match, @delivery_fields) == Map.take(current, @delivery_fields) and
           Repo.exists?(from(user in User, where: user.id == ^match.recipient_id)) do
        {:ok, :eligible}
      else
        {:ok, :terminated}
      end
    end
  end

  @doc "仅用于隔离调用。调用者须持有 CMS 原来源及当前公开读取核验，并传播错误使事务回滚。"
  def claim_in_transaction(registry, %Match{authorization_type: :public_post} = origin) do
    with {:ok, origin} <- validate_origin(origin),
         {:ok, domains} <- Subs.Query.boundaries([origin.community_ref]),
         {:ok, current} <- Subs.Query.current(origin.community_ref, origin.recipient_id),
         {:ok, attrs} <- eligible(origin, domains[origin.community_ref], current) do
      insert(registry, attrs)
    end
  end

  def claim_in_transaction(_, _), do: {:error, :invalid_match_origin}

  @page_size 4

  @doc "CMS 已锁定原域及公开资源；以同一规则快照写入有界一页。"
  def claim_post_page(registry, fact, domain, source_id, after_id) do
    if Repo.in_transaction?() do
      claim_locked_page(registry, fact, domain, source_id, after_id)
    else
      {:error, :transaction_required}
    end
  end

  defp claim_locked_page(registry, fact, domain, source_id, after_id) do
    if current_domain?(fact, domain) do
      with {:ok, candidates} <- Subs.Query.post_candidates(fact, after_id, @page_size + 1),
           {page, remaining} = Enum.split(candidates, @page_size),
           {:ok, matches} <- claim_candidates(registry, fact, source_id, page) do
        next = if remaining != [], do: List.last(page).condition_id
        {:ok, %{count: length(matches), next: next, matches: matches}}
      end
    else
      {:ok, %{count: 0, next: nil, matches: []}}
    end
  end

  defp current_domain?(fact, domain) do
    is_integer(fact.rule_boundary) and is_integer(fact.post_enabled_from_boundary) and
      domain.community_ref == fact.community_ref and domain.boundary >= fact.rule_boundary and
      domain.post_generation == fact.post_generation and
      domain.post_enabled_from_boundary == fact.post_enabled_from_boundary
  end

  defp claim_candidates(registry, fact, source_id, candidates) do
    original =
      fact
      |> Map.take(@origin_fields)
      |> Map.merge(%{
        source_event_id: source_id,
        condition_option_type: :post_publication,
        authorization_type: :public_post,
        post_enabled_from_boundary: fact.post_enabled_from_boundary
      })

    Enum.reduce_while(candidates, {:ok, []}, fn candidate, {:ok, matches} ->
      attrs = original |> Map.merge(candidate) |> Map.put(:match_ref, Ecto.UUID.generate())

      case insert(registry, attrs) do
        {:ok, match} -> {:cont, {:ok, [match | matches]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp validate_origin(origin) do
    changeset =
      %Match{}
      |> Ecto.Changeset.cast(Map.take(origin, @origin_fields), @origin_fields)
      |> Ecto.Changeset.validate_required(@origin_fields)
      |> Ecto.Changeset.validate_number(:scope_ref, greater_than: 0)
      |> Ecto.Changeset.validate_number(:recipient_id, greater_than: 0)
      |> Ecto.Changeset.validate_number(:condition_id, greater_than: 0)
      |> Ecto.Changeset.validate_number(:rule_boundary, greater_than_or_equal_to: 0)
      |> Ecto.Changeset.validate_number(:post_generation, greater_than: 0)

    Ecto.Changeset.apply_action(changeset, :insert)
  end

  defp eligible(origin, domain, current) do
    with %{condition_id: id} <- current,
         true <- id == origin.condition_id,
         true <- origin.rule_boundary <= domain.boundary,
         true <- domain.post_generation == origin.post_generation,
         starts = [current.module_start, current.condition_start, current.channel_start],
         true <- Enum.all?(starts, &(is_integer(&1) and &1 <= origin.rule_boundary)) do
      attrs =
        origin
        |> Map.take(@origin_fields)
        |> Map.merge(
          Map.take(current, [
            :subscription_id,
            :active_period,
            :channel_generation,
            :condition_start,
            :channel_start
          ])
        )
        |> Map.merge(%{
          match_ref: Ecto.UUID.generate(),
          condition_option_type: :post_publication,
          authorization_type: :public_post,
          post_enabled_from_boundary: current.module_start,
          subscription_revision: current.revision
        })

      {:ok, attrs}
    else
      _ -> {:error, :match_ineligible}
    end
  end

  defp insert(registry, attrs) do
    case Repo.insert_all(Match, [attrs],
           conflict_target: @key,
           on_conflict: :nothing,
           returning: true
         ) do
      {1, [record]} ->
        with {:ok, _} <- GroupherServer.Subs.EmailAuthorization.freeze(record) do
          publish(registry, record)
        end

      {0, []} ->
        existing(attrs)
    end
  end

  defp existing(attrs) do
    case Repo.get_by(Match, Map.to_list(Map.take(attrs, @key))) do
      %Match{authorization_type: :public_post} = record ->
        if Map.take(record, @origin_fields) == Map.take(attrs, @origin_fields) do
          {:ok, record}
        else
          {:error, :match_conflict}
        end

      %Match{} ->
        {:error, :match_conflict}

      nil ->
        {:error, :match_unavailable}
    end
  end

  defp publish(registry, record) do
    with {:ok, _} <-
           EventHub.persist(
             registry,
             :subs_match_created,
             1,
             Map.take(record, @event_payload),
             event_meta(record)
           ) do
      {:ok, record}
    end
  end

  defp event_meta(record) do
    %Meta{
      operation_ref: record.operation_ref,
      suboperation_ref: record.match_ref,
      causation_id: record.source_event_id,
      occurred_at: record.occurred_at
    }
  end
end
