defmodule GroupherServer.Analysis.InteractionCheckpoints do
  @moduledoc """
  按 UTC 周边界发布累计检查点，迟到动作使后续点失效并逐段修正。

      dirty_from / published_until -> bounded hour sum -> checkpoint + progress
  """

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.ArticleInsights.Calendar
  alias Analysis.Model.{InteractionCheckpoint, InteractionHour, InteractionProgress}

  @doc "是否存在须修正的完整周或尚未生成的周期检查点。"
  def pending? do
    Repo.exists?(pending_query())
  end

  @doc "每次最多修复二十五个目标各一个周段，不依赖新增互动。"
  def repair do
    ids =
      Repo.all(
        from(p in pending_query(),
          order_by: [asc: p.dirty_from, asc: p.id],
          limit: 25,
          select: p.id
        )
      )

    results = ids |> Enum.chunk_every(8) |> Enum.flat_map(&repair_targets/1)

    case Enum.filter(results, &match?({:error, _}, &1)) do
      [] -> {:ok, results}
      failures -> {:error, {:interaction_checkpoint_repair_failed, failures}}
    end
  end

  # Share the article/progress locks and transaction across a bounded set of
  # targets. If the batch fails, retain the original single-target isolation.
  defp repair_targets([id]), do: [repair_target(id)]

  defp repair_targets(ids) do
    result =
      try do
        Repo.transact_result(fn ->
          article_ids =
            Repo.all(from(p in InteractionProgress, where: p.id in ^ids, select: p.article_id))

          articles =
            Repo.all(
              from(a in CMS.Model.Article,
                where: a.id in ^article_ids,
                order_by: a.id,
                select: a.id,
                lock: "FOR KEY SHARE"
              )
            )

          progresses =
            Repo.all(
              from(p in InteractionProgress,
                where: p.id in ^ids and p.article_id in ^articles,
                order_by: [p.article_id, p.type, p.emotion],
                lock: "FOR UPDATE"
              )
            )
            |> Map.new(&{&1.id, &1})

          results =
            Enum.map(ids, fn id ->
              case Map.fetch(progresses, id) do
                {:ok, progress} -> advance(progress)
                :error -> {:ok, :deleted}
              end
            end)

          {:ok, results}
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_checkpoint_batch_failed}
      end

    case result do
      {:ok, results} -> results
      {:error, _reason} -> Enum.map(ids, &repair_target/1)
    end
  end

  @doc "复用累计检查点修复条件，供派发器探测。"
  def pending_query do
    boundary = Calendar.floor(DateTime.utc_now(:second), :week)

    retry_before = DateTime.add(DateTime.utc_now(:second), -5, :second)

    from(p in InteractionProgress,
      join: a in CMS.Model.Article,
      on: a.id == p.article_id,
      where: is_nil(p.failure_reason) or p.updated_at <= ^retry_before,
      where: (not is_nil(p.dirty_from) and p.dirty_from < ^boundary) or is_nil(p.published_until)
    )
  end

  defp repair_target(id) do
    Repo.transact_result(fn ->
      with article_id when not is_nil(article_id) <-
             Repo.one(from(p in InteractionProgress, where: p.id == ^id, select: p.article_id)),
           article_id when not is_nil(article_id) <-
             Repo.one(
               from(a in CMS.Model.Article,
                 where: a.id == ^article_id,
                 select: a.id,
                 lock: "FOR KEY SHARE"
               )
             ),
           %InteractionProgress{} = progress <-
             Repo.one(from(p in InteractionProgress, where: p.id == ^id, lock: "FOR UPDATE")) do
        advance(progress)
      else
        nil -> {:ok, :deleted}
      end
    end)
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      {:error, {:interaction_checkpoint_target_failed, id, error}}
  end

  defp advance(progress) do
    now = DateTime.utc_now(:second)
    boundary = Calendar.floor(now, :week)
    start = progress.dirty_from || progress.published_until
    anchor = anchor(progress, start)

    {cutoff, total} =
      if anchor,
        do: {anchor.cutoff_at, anchor.total},
        else: {initial_cutoff(progress, boundary), 0}

    if DateTime.compare(cutoff, boundary) == :lt do
      ending = DateTime.add(cutoff, 168, :hour)

      net =
        Repo.one(
          from(h in hours(progress),
            where: h.bucket_started_at >= ^cutoff and h.bucket_started_at < ^ending,
            select: coalesce(type(sum(h.net), :integer), 0)
          )
        )

      value = total + net

      if value < 0 do
        Repo.update_all(from(p in InteractionProgress, where: p.id == ^progress.id),
          set: [failure_reason: "negative_total", updated_at: now]
        )

        {:ok, :pending}
      else
        Repo.insert_all(
          InteractionCheckpoint,
          [
            %{
              article_id: progress.article_id,
              type: progress.type,
              emotion: progress.emotion,
              cutoff_at: ending,
              total: value,
              generation: progress.generation,
              inserted_at: now,
              updated_at: now
            }
          ],
          conflict_target: [:article_id, :type, :emotion, :cutoff_at],
          on_conflict: {:replace, [:total, :generation, :updated_at]}
        )

        advance_progress(progress, ending, boundary, now)
      end
    else
      advance_progress(progress, boundary, boundary, now)
    end
  end

  defp anchor(_progress, nil), do: nil

  defp anchor(progress, start) do
    Repo.one(
      from(c in InteractionCheckpoint,
        where:
          c.article_id == ^progress.article_id and c.type == ^progress.type and
            c.emotion == ^progress.emotion and c.cutoff_at <= ^start,
        order_by: [desc: c.cutoff_at],
        limit: 1
      )
    )
  end

  defp initial_cutoff(progress, boundary) do
    case Repo.one(from(h in hours(progress), select: min(h.bucket_started_at))) do
      nil -> boundary
      first -> Calendar.floor(first, :week)
    end
  end

  defp hours(progress) do
    from(h in InteractionHour,
      where:
        h.article_id == ^progress.article_id and h.type == ^progress.type and
          h.emotion == ^progress.emotion
    )
  end

  defp advance_progress(progress, ending, boundary, now) do
    finished = DateTime.compare(ending, boundary) != :lt

    attrs = [
      cursor_at: ending,
      dirty_from: if(finished, do: nil, else: ending),
      calculating_until: if(finished, do: nil, else: boundary),
      published_until: if(finished, do: ending, else: progress.published_until || ending),
      failure_reason: nil,
      updated_at: now
    ]

    Repo.update_all(
      from(p in InteractionProgress,
        where: p.id == ^progress.id and p.generation == ^progress.generation
      ),
      set: attrs
    )

    {:ok, :advanced}
  end
end
