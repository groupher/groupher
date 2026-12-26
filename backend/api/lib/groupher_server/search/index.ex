defmodule GroupherServer.Search.Index do
  @moduledoc """
  按引擎返回顺序批量确认候选。游标仅推进至最后一条已交付命中。

      签名位置 -> 有界候选批次 -> 领域确认 -> 原序交付与预读
  """

  alias Helper.ORM.Pagi.{CursorCodec, Page}
  @surface "search.index"
  @order %{"fields" => ["relevance", "key"], "directions" => ["desc", "asc"]}
  @first_refill 64
  @max_refill 128

  @doc "执行索引查询或建议，建议不预读下一条。"
  def run(plan, ctx, params) do
    limit = if params, do: params.first + 1, else: ctx.suggest_limit
    version = plan.spec.engine.version()

    with {:ok, position, ctx} <- position(plan, ctx, version, params),
         {:ok, hits} <- candidates(plan, ctx, position, limit),
         true <- plan.spec.engine.version() == version do
      if params do
        page(hits, params, plan, ctx, version)
      else
        {:ok, Enum.map(hits, &elem(&1, 1))}
      end
    else
      false -> {:error, :source_unavailable}
      error -> error
    end
  end

  defp candidates(%{query: %{scopes: []}}, _, _, _), do: {:ok, []}

  defp candidates(plan, ctx, position, limit) do
    fetch(plan, ctx, position, limit, ctx.candidate_limit, [], limit)
  end

  defp position(_, ctx, _, nil), do: {:ok, nil, ctx}
  defp position(_, ctx, _, %{after: nil}), do: {:ok, nil, ctx}

  defp position(plan, ctx, version, %{after: cursor}) do
    with {:ok, payload} <- CursorCodec.decode(cursor, surface: @surface, order: @order),
         {:ok, [position, anchor]} <- Jason.decode(payload.cursor),
         {:ok, time, 0} <- DateTime.from_iso8601(anchor),
         ctx = %{ctx | anchor: time},
         true <- fingerprint(plan, ctx, version) == payload.fingerprint do
      {:ok, position, ctx}
    else
      {:error, _} = error -> error
      _ -> {:error, :cursor_query_mismatch}
    end
  end

  defp fingerprint(plan, ctx, version) do
    entry =
      case ctx.entry do
        {name, _} -> name
        name -> name
      end

    binding = {plan.query, ctx.actor, ctx.purpose, entry, ctx.anchor, version}
    :crypto.hash(:sha256, :erlang.term_to_binary(binding)) |> Base.encode64()
  end

  defp page(hits, params, plan, ctx, version) do
    {delivered, extra} = Enum.split(hits, params.first)

    with {:ok, first} <- cursor(List.first(delivered), plan, ctx, version),
         {:ok, last} <- cursor(List.last(delivered), plan, ctx, version) do
      {:ok,
       %Page.Cursor{
         entries: Enum.map(delivered, &elem(&1, 1)),
         start_cursor: first,
         end_cursor: last,
         has_previous_page: not is_nil(params.after),
         has_next_page: extra != []
       }}
    end
  end

  defp cursor(nil, _, _, _), do: {:ok, nil}

  defp cursor({position, _}, plan, ctx, version) do
    CursorCodec.encode(%{
      surface: @surface,
      order: @order,
      fingerprint: fingerprint(plan, ctx, version),
      cursor: Jason.encode!([position, DateTime.to_iso8601(ctx.anchor)])
    })
  end

  defp fetch(_, _, _, _, 0, _, _), do: {:error, :budget_exceeded}

  defp fetch(plan, ctx, position, needed, remaining, hits, batch) do
    size = min(batch, remaining)

    with true <- System.monotonic_time(:millisecond) < ctx.deadline,
         {:ok, %{candidates: candidates, exhausted: exhausted}} <-
           plan.spec.engine.fetch(plan.query, ctx, position, size),
         {:ok, candidates} <- validate_batch(candidates, size, exhausted),
         {:ok, accepted} <- confirm(plan, ctx, candidates) do
      cond do
        exhausted or length(accepted) >= needed ->
          {:ok, Enum.reverse(hits, Enum.take(accepted, needed))}

        candidates == [] ->
          {:error, :source_unavailable}

        true ->
          last = List.last(candidates)

          fetch(
            plan,
            ctx,
            last.position,
            needed - length(accepted),
            remaining - length(candidates),
            Enum.reverse(accepted, hits),
            refill_size(batch)
          )
      end
    else
      false -> {:error, :budget_exceeded}
      {:error, _} = error -> error
      _ -> {:error, :source_unavailable}
    end
  end

  defp refill_size(batch) when batch < @first_refill, do: @first_refill
  defp refill_size(_), do: @max_refill

  defp validate_batch(candidates, size, exhausted)
       when is_list(candidates) and is_boolean(exhausted) do
    valid =
      Enum.all?(
        candidates,
        &match?(
          %{key: key, revision: revision, position: position}
          when not is_nil(key) and not is_nil(revision) and not is_nil(position),
          &1
        )
      )

    if valid and length(candidates) <= size and
         length(Enum.uniq_by(candidates, & &1.key)) == length(candidates) do
      {:ok, candidates}
    else
      {:error, :source_unavailable}
    end
  end

  defp validate_batch(_, _, _), do: {:error, :source_unavailable}

  defp confirm(_, _, []), do: {:ok, []}

  defp confirm(plan, ctx, candidates) do
    with {:ok, hits} <- plan.spec.provider.search(plan.query, ctx, candidates),
         true <- is_list(hits) and Enum.all?(hits, &match?(%{key: _}, &1)),
         by_key = Map.new(hits, &{&1.key, &1}),
         true <- map_size(by_key) == length(hits) do
      accepted =
        for candidate <- candidates, hit = by_key[candidate.key], do: {candidate.position, hit}

      if length(accepted) == length(hits) do
        {:ok, accepted}
      else
        {:error, :source_unavailable}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :source_unavailable}
    end
  end
end
