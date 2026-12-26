defmodule GroupherServer.Subs.Persist.Matches do
  @moduledoc """
  在调用者已核验公开来源的事务内，固定站内命中并登记首次 EventHub 交接。

      原事实 -> 域锁与本人区间 -> Match + EventHub
  """

  alias GroupherServer.{EventHub, Repo, Subs}
  alias EventHub.Meta
  alias Subs.Model.Match

  @origin_fields ~w(community_ref recipient_id condition_id scope_ref target_ref occurrence_ref
                    selection_ref source_event_id operation_ref occurred_at rule_boundary post_generation)a
  @key ~w(condition_id scope_ref occurrence_ref)a
  @event_payload ~w(match_ref recipient_id scope_ref occurrence_ref target_ref)a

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
      {1, [record]} -> publish(registry, record)
      {0, []} -> existing(attrs)
    end
  end

  defp existing(attrs) do
    case Repo.get_by(Match, Map.to_list(Map.take(attrs, @key))) do
      %Match{} = record ->
        if Map.take(record, @origin_fields) == Map.take(attrs, @origin_fields) do
          {:ok, record}
        else
          {:error, :match_conflict}
        end

      nil ->
        {:error, :match_unavailable}
    end
  end

  defp publish(registry, record) do
    meta = %Meta{
      operation_ref: record.operation_ref,
      suboperation_ref: record.match_ref,
      causation_id: record.source_event_id,
      occurred_at: record.occurred_at
    }

    with {:ok, _} <-
           EventHub.persist(
             registry,
             :subs_match_created,
             1,
             Map.take(record, @event_payload),
             meta
           ) do
      {:ok, record}
    end
  end
end
