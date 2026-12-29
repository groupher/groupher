defmodule GroupherServer.Subs.Persist.ResourceMatches do
  @moduledoc """
  只消费已核对的公开评论发生，原关系变化不重新分配发生身份。

      锁定来源和域 -> 条件页 -> 原 Match 和交接
  """

  alias GroupherServer.{Repo, Subs}
  alias Subs.Model.Match

  @size 4
  @key [:condition_id, :scope_ref, :occurrence_ref]
  @origin ~w(community_ref target_ref scope_ref occurrence_ref resource_occurrence operation_ref
             selection_ref occurred_at rule_boundary post_generation post_enabled_from_boundary)a
  @proof ~w(subscription_id condition_id active_period channel_generation condition_start
            channel_start post_generation)a

  @doc "在原事务内只取下一页，新增条件不得穿过原边界。"
  def claim_page(fact, domain, source_id, after_id) do
    if current_domain?(fact, domain) do
      with {:ok, rows} <- Subs.Query.resource_candidates(fact, after_id, @size + 1),
           {page, rest} = Enum.split(rows, @size),
           {:ok, _} <- claim(fact, source_id, page) do
        {:ok, if(rest != [], do: List.last(page).condition_id)}
      end
    else
      {:ok, nil}
    end
  end

  @doc "校验原发生与当前选项，变化代次只终结旧资格。"
  def verify(match, fact, domain) do
    with true <- match.authorization_type == :public_post_resource,
         true <- match.condition_option_type == fact.option_type,
         true <- Map.take(match, @origin) == Map.take(fact, @origin),
         true <- match.resource_scope_ref == fact.scope_ref,
         true <- match.private_boundary == Map.get(fact, :private_boundary),
         {:ok, current} <-
           Subs.Query.current(
             fact.community_ref,
             match.recipient_id,
             fact.scope_ref,
             fact.option_type
           ) do
      if Subs.Membership.verify(match, fact) == {:ok, :eligible} and
           current_domain?(fact, domain) and is_map(current) and
           Map.take(match, @proof) == Map.take(current, @proof) do
        {:ok, :eligible}
      else
        {:ok, :terminated}
      end
    else
      false -> {:error, :match_conflict}
    end
  end

  defp current_domain?(fact, domain) do
    domain.community_ref == fact.community_ref and domain.boundary >= fact.rule_boundary and
      domain.post_generation == fact.post_generation and
      domain.post_enabled_from_boundary == fact.post_enabled_from_boundary
  end

  defp claim(fact, source_id, rows) do
    attrs =
      fact
      |> Map.take(@origin)
      |> Map.merge(%{
        authorization_type: :public_post_resource,
        condition_option_type: fact.option_type,
        resource_scope_ref: fact.scope_ref,
        source_event_id: source_id
      })

    Enum.reduce_while(rows, {:ok, :saved}, fn row, result ->
      record = Map.merge(attrs, row) |> Map.put(:match_ref, Ecto.UUID.generate())

      case insert(record) do
        {:ok, _} -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp insert(attrs) do
    case Repo.insert_all(Match, [attrs], on_conflict: :nothing, returning: true) do
      {1, [record]} ->
        with {:ok, _} <- GroupherServer.Subs.EmailAuthorization.freeze(record) do
          Subs.ResourceEvents.publish(record)
        end

      {0, []} ->
        existing(attrs)
    end
  end

  defp existing(attrs) do
    case Repo.get_by(Match, Map.to_list(Map.take(attrs, @key))) do
      %Match{authorization_type: :public_post_resource} = record ->
        fields = Map.keys(attrs) -- [:match_ref]

        if Map.take(record, fields) == Map.take(attrs, fields) do
          {:ok, record}
        else
          {:error, :match_conflict}
        end

      _ ->
        {:error, :match_conflict}
    end
  end
end
