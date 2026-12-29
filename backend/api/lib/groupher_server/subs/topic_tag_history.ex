defmodule GroupherServer.Subs.TopicTagHistory do
  @moduledoc """
  仅使用 CMS 完整绑定区间和原始选版交接复核话题标签。

      绑定修订 -> 原选版或标签事件 -> 当前匹配核验 -> 连续命中后缀
  """
  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias EventHub.Model.Event

  @limit 128

  @doc "只处理标签、固定类型及可独立核验的全文条件。"
  def supported?(%{"sources" => [%{"filter" => filter}]} = query) do
    is_binary(Map.get(query, "text", "")) and tagged?(filter) and supported_filter?(filter)
  end

  def supported?(_), do: false

  defp tagged?(%{"and" => children}) when is_list(children), do: Enum.any?(children, &tagged?/1)
  defp tagged?(%{"field" => "tag"}), do: true
  defp tagged?(_), do: false

  defp supported_filter?(%{"and" => children}) when is_list(children) and children != [] do
    Enum.all?(children, &supported_filter?/1)
  end

  defp supported_filter?(%{"field" => "tag", "op" => "eq", "value" => value}) do
    is_binary(value)
  end

  defp supported_filter?(%{"field" => "tag", "op" => "in", "value" => values}) do
    is_list(values) and values != [] and Enum.all?(values, &is_binary/1)
  end

  defp supported_filter?(%{"field" => "type", "op" => "eq", "value" => "article"}), do: true
  defp supported_filter?(%{"field" => "thread", "op" => "eq", "value" => "post"}), do: true
  defp supported_filter?(_), do: false

  @doc "只在原发布锁与完整选版链下装配标签区间。"
  def load(registry, [%{fact: fact, domain: domain} | _] = history) do
    with true <- Repo.in_transaction?(),
         {:ok, %{head: head, rows: rows}} <-
           CMS.post_topic_tag_history_in_transaction(fact.occurrence_ref),
         true <- is_integer(head) and head in 1..@limit and length(rows) == head,
         true <- valid_rows?(rows, fact, domain),
         {:ok, entries} <- associate(registry, rows, history, fact) do
      {:ok, entries}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp valid_rows?(rows, fact, domain) do
    Enum.all?(Enum.with_index(rows, 1), fn {row, index} ->
      row.revision == index and row.instance_id == fact.scope_ref and
        row.post_generation == fact.post_generation and
        valid_boundary?(fact.private_boundary, row.private_boundary) and
        row.rule_boundary in fact.rule_boundary..domain.boundary and
        is_integer(row.actor_id) and row.actor_id > 0 and
        is_list(row.tags) and Enum.all?(row.tags, &valid_tag?/1) and
        (index != 1 or
           (row.type == "publication" and row.rule_boundary == fact.rule_boundary and
              row.private_boundary == fact.private_boundary))
    end) and
      Enum.all?(Enum.chunk_every(rows, 2, 1, :discard), fn [prior, next] ->
        next.rule_boundary >= prior.rule_boundary and
          valid_boundary?(prior.private_boundary, next.private_boundary) and
          (next.type != "tags" or next.tags != prior.tags)
      end)
  end

  defp valid_boundary?(nil, nil), do: true

  defp valid_boundary?(prior, current) when is_integer(prior) and is_integer(current) do
    prior > 0 and current >= prior
  end

  defp valid_boundary?(_, _), do: false

  defp valid_tag?(%{"id" => id, "slug" => slug}) do
    is_integer(id) and id > 0 and is_binary(slug)
  end

  defp valid_tag?(_), do: false

  defp associate(registry, rows, history, fact) do
    events =
      Repo.all(
        from(e in Event,
          where: e.type == "subs_post_topic_tags" and e.payload_version == 1,
          where: fragment("? ->> 'publication_ref'", e.payload) == ^fact.occurrence_ref,
          limit: ^(@limit + 1)
        )
      )

    if length(events) == Enum.count(rows, &(&1.type == "tags")) do
      attach(registry, rows, history, fact, Map.new(events, &{&1.payload["revision"], &1.id}), [])
    else
      {:error, :topic_source_unverified}
    end
  end

  defp attach(_, [], [], _, _, entries), do: {:ok, Enum.reverse(entries)}

  defp attach(registry, [%{type: "tags"} = row | rest], history, fact, ids, [prior | _] = entries) do
    with true <- row.snapshot_id == prior.row.snapshot_id,
         {:ok, id} <- Map.fetch(ids, row.revision),
         {:ok, event} <- EventHub.source_event(registry, id, :subs_post_topic_tags, 1),
         true <- event.payload == Subs.TopicEvents.tags_payload(fact, row),
         true <- event.meta.operation_ref == row.operation_ref,
         true <- event.meta.suboperation_ref == to_string(fact.scope_ref),
         true <- event.meta.occurred_at == row.occurred_at do
      version = tag_version(prior.version, event)
      entry = %{row: row, version: version, event_id: event.id}
      attach(registry, rest, history, fact, ids, [entry | entries])
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp attach(registry, [row | rest], [version | history], fact, ids, entries) do
    first = version.revision == 1
    expected = if first, do: fact.selection_operation_ref, else: version.fact.operation_ref
    type = if first, do: "publication", else: "selection"

    if row.type == type and row.operation_ref == expected and
         row.snapshot_id == version.fact.selection_ref and
         row.rule_boundary == version.fact.rule_boundary and
         row.private_boundary == version.fact.private_boundary do
      entry = %{row: row, version: version, event_id: version.root.id}
      attach(registry, rest, history, fact, ids, [entry | entries])
    else
      {:error, :topic_source_unverified}
    end
  end

  defp attach(_, _, _, _, _, _), do: {:error, :topic_source_unverified}

  defp tag_version(previous, event) do
    fact =
      Map.merge(previous.fact, %{
        occurrence_ref: event.id,
        operation_ref: event.meta.operation_ref,
        occurred_at: event.meta.occurred_at,
        rule_boundary: event.payload.boundary,
        private_boundary: event.payload[:private_boundary],
        author_id: event.payload.actor_id
      })

    %{previous | root: event, fact: fact}
  end

  @doc "保留正文与固定维度，标签只从原绑定历史计算。"
  def body_query(query) do
    Map.put(query, "sources", [
      %{
        "resource" => "artiment",
        "filter" => %{"field" => "thread", "op" => "eq", "value" => "post"}
      }
    ])
  end

  @doc "按每版正文与原标签变化复核连续后缀，不从当前标签推回历史。"
  def decide(row, entries, result, bodies \\ %{})

  def decide(row, [_ | _] = entries, {outcome, proof}, bodies) do
    current = List.last(entries)

    with true <- supported?(row.topic_query),
         [%{"filter" => filter}] <- row.topic_query["sources"],
         true <- outcome in [:matched, :not_matched],
         true <- proof.tag_digest == search_digest(current.row.tags),
         {:ok, eligible} <- continuous(entries, row, filter, bodies),
         true <- outcome == :matched == (eligible != []) do
      eligible
      |> Enum.find(&(&1.row.actor_id != row.recipient_id))
      |> first_eligible(row)
    else
      _ -> {:ok, :pending}
    end
  end

  def decide(_, _, _, _), do: {:ok, :pending}

  defp continuous(entries, row, filter, bodies) do
    entries
    |> Enum.reverse()
    |> Enum.reduce_while({:ok, []}, fn entry, {:ok, suffix} ->
      cond do
        entry.row.rule_boundary < row.condition_start ->
          {:halt, {:ok, suffix}}

        not matches?(filter, entry.row.tags) ->
          {:halt, {:ok, suffix}}

        not member?(entry, row) ->
          {:halt, {:ok, suffix}}

        Map.get(row.topic_query, "text", "") == "" ->
          {:cont, {:ok, [entry | suffix]}}

        true ->
          case Map.get(bodies, entry.version.revision) do
            {:matched, _} -> {:cont, {:ok, [entry | suffix]}}
            {:not_matched, _} -> {:halt, {:ok, suffix}}
            _ -> {:halt, {:error, :topic_source_unverified}}
          end
      end
    end)
  end

  defp member?(%{row: %{private_boundary: nil}}, row), do: is_nil(Map.get(row, :member_id))
  defp member?(entry, row), do: Subs.TopicMembership.status(row, entry.version.fact) == :eligible

  defp first_eligible(nil, _), do: {:ok, :skip}

  defp first_eligible(%{row: %{rule_boundary: boundary}}, %{channel_start: start})
       when boundary < start do
    {:ok, :skip}
  end

  defp first_eligible(%{version: nil}, _), do: {:ok, :pending}
  defp first_eligible(entry, _), do: {:ok, entry}

  defp matches?(%{"and" => children}, tags), do: Enum.all?(children, &matches?(&1, tags))

  defp matches?(%{"field" => "tag", "op" => "eq", "value" => value}, tags) do
    Enum.any?(tags, &(&1["slug"] == value))
  end

  defp matches?(%{"field" => "tag", "op" => "in", "value" => values}, tags) do
    Enum.any?(tags, &(&1["slug"] in values))
  end

  defp matches?(filter, _), do: supported_filter?(filter)

  defp search_digest(tags) do
    tags
    |> Enum.map(&[&1["id"], &1["slug"]])
    |> Enum.sort()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end
end
