defmodule GroupherServer.Test.Subs.TopicRules do
  @moduledoc """
  S4 隔离规则。只消费给定的权威匹配结果，不推断未提供的版本、授权或连续证明。

      规范条件 -> 当前输入与连续后缀 -> 首次归属 -> 站内展示键
  """

  alias GroupherServer.{CMS, Search}
  alias Search.{Filter, Query}

  def validate(input, community, recipient)
      when is_binary(community) and byte_size(community) > 0 and is_integer(recipient) and
             recipient > 0 do
    with {:ok, query} <- Query.decode(input),
         %Query{
           communities: [^community],
           text: "",
           sort: [],
           sources: [%{"resource" => "artiment", "filter" => filter}]
         } <- query,
         true <- conjunction?(filter),
         {:ok, _} <- Filter.bind(filter, CMS.direct_match_fields(), recipient),
         {:ok, canonical} <- Query.encode(query) do
      {:ok, canonical}
    else
      {:error, _} = error -> error
      _ -> {:error, :unsupported_match_condition}
    end
  end

  def validate(_, _, _), do: {:error, :invalid_match_context}

  defp conjunction?(%{"and" => [_ | _] = children}), do: Enum.all?(children, &conjunction?/1)
  defp conjunction?(%{"field" => _}), do: true
  defp conjunction?(_), do: false

  def decide(%{authorization: :revoked}, _, _), do: {:ok, :terminated}
  def decide(%{field_status: :retired}, _, _), do: {:ok, :terminated}
  def decide(%{authorization: status}, _, _) when status != :eligible, do: {:ok, :pending}
  def decide(%{field_status: status}, _, _) when status != :available, do: {:ok, :pending}

  def decide(rule, current, history) do
    cond do
      current.scope != rule.scope or current.community != rule.community -> {:ok, :terminated}
      current.recipient != rule.recipient -> {:ok, :pending}
      current.authorization == :revoked -> {:ok, :terminated}
      current.authorization != :eligible -> {:ok, :pending}
      current.author == rule.recipient -> {:ok, :skip}
      current.outcome == :not_matched -> {:ok, :skip}
      current.outcome != :matched -> {:ok, :pending}
      current.coverage != :verified -> {:ok, :pending}
      true -> select(rule, current, history)
    end
  end

  defp select(rule, current, history) do
    ordered = history |> Enum.uniq() |> Enum.sort_by(& &1.revision)

    complete? =
      List.last(ordered) == current and
        Enum.all?(Enum.with_index(ordered, 1), fn {fact, revision} ->
          fact.revision == revision and fact.scope == rule.scope and
            fact.community == rule.community and
            fact.outcome in [:matched, :not_matched] and
            fact.authorization in [:eligible, :revoked] and
            fact.recipient == rule.recipient and fact.target == current.target and
            fact.condition == rule.condition and fact.coverage == :verified
        end)

    if complete? do
      ordered
      |> Enum.reverse()
      |> Enum.take_while(fn fact ->
        fact.outcome == :matched and fact.boundary >= rule.start and
          fact.period == rule.period and fact.authorization == :eligible
      end)
      |> Enum.filter(& &1.trigger?)
      |> List.last()
      |> claim(rule)
    else
      {:ok, :pending}
    end
  end

  defp claim(nil, _), do: {:ok, :skip}

  defp claim(fact, rule) do
    if fact.boundary >= rule.inbox_start do
      {:ok,
       %{
         identity: {rule.condition, rule.scope, fact.target},
         display: {rule.recipient, rule.scope, fact.target, fact.occurrence, :inbox},
         anchor: fact.occurred_at
       }}
    else
      {:ok, :skip}
    end
  end

  def group(matches) do
    unique = Enum.uniq(matches)

    if length(unique) == length(Enum.uniq_by(unique, & &1.identity)) do
      {:ok, Enum.group_by(unique, & &1.display, & &1.identity)}
    else
      {:error, :conflicting_first_claim}
    end
  end
end
