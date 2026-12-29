defmodule GroupherServer.Subs.TopicRules do
  @moduledoc """
  S4 隔离规则与直接条件验证。只消费给定的权威匹配结果，不推断未提供的版本、授权或连续证明。

      规范条件 -> 当前输入与连续后缀 -> 首次归属 -> 站内展示键
  """

  alias GroupherServer.Search

  @rule_limit 20
  @batch_limit 32

  def rule_limit, do: @rule_limit
  def batch_limit, do: @batch_limit

  def room?(conditions, community, recipient) do
    count =
      Enum.count(conditions, fn condition ->
        condition.community == community and condition.recipient == recipient and
          is_nil(condition.ended_at_boundary)
      end)

    count < @rule_limit
  end

  @doc "只消费同一目标、已按 ID 排序的候选。续领以最后已交接项为游标。"
  def page(candidates, cursor, upper) do
    rows =
      candidates
      |> Stream.filter(&(&1.id > cursor and &1.id <= upper))
      |> Enum.take(@batch_limit + 1)

    {page, rest} = Enum.split(rows, @batch_limit)
    next = if rest != [], do: List.last(page).id
    {:ok, %{items: page, next: next}}
  end

  @doc "保存时固定匹配语义，升级不得重新解释旧谓词。"
  def semantics(%{"text" => text}) when is_binary(text) and text != "", do: "post-fulltext:1"
  def semantics(_), do: "post-direct:1"

  @doc "仅 Search 明确永久下线的字段终止条件，未知字段保留待查。"
  def field_status(%{"sources" => [%{"filter" => filter}]}) do
    statuses =
      Enum.map(fields(filter), fn field ->
        {:ok, status} = Search.match_field_status({:article, :post}, field)
        status
      end)

    cond do
      :retired in statuses -> :retired
      statuses != [] and Enum.all?(statuses, &(&1 == :available)) -> :available
      true -> :unknown
    end
  end

  def field_status(_), do: :unknown

  defp fields(%{"and" => children}), do: Enum.flat_map(children, &fields/1)
  defp fields(%{"field" => field}), do: [field]
  defp fields(_), do: []

  @doc "选版只覆盖固定输入，标签等可变字段须另有连续变更证明。"
  def selection_covered?(%{"sources" => [%{"filter" => filter}]}), do: fixed_filter?(filter)
  def selection_covered?(_), do: false

  defp fixed_filter?(%{"and" => children}) when is_list(children) and children != [] do
    Enum.all?(children, &fixed_filter?/1)
  end

  defp fixed_filter?(%{"field" => field}), do: field in ["title", "type", "thread"]
  defp fixed_filter?(_), do: false

  defdelegate validate(input, community, recipient), to: Search, as: :validate_topic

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
      current.coverage != :verified -> {:ok, :pending}
      current.outcome == :not_matched -> {:ok, :skip}
      current.outcome != :matched -> {:ok, :pending}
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
