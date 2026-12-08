defmodule GroupherServer.CMS.Interactions.MemberPreviews.Workflow do
  @moduledoc """
  Coalesces changed facts into durable, bounded member previews.

  A writer holds the ReactionInfo or EmotionInfo row before requesting a batch.
  Refresh and recovery lock that same row before checking the pending generation.

      reaction transaction -> pending batch -> worker -> persisted member list
  """
  import Ecto.Query
  alias Ecto.Multi
  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Interactions.MemberPreviews.{Cache, Projection}
  alias CMS.Interactions.Model.MemberPreviewBatch

  @terminal_states ~w(cancelled discarded completed)
  @window_ms 250

  @doc "Schedules the first refresh of a changed list in the current writer transaction."
  def request(_info, _target_id, :report), do: {:ok, :pass}

  def request(info, target_id, reaction) do
    info |> Projection.key(target_id, reaction) |> request_key()
  end

  @doc "Schedules generation when a persisted list differs from its current ordered facts."
  def generate(key) do
    Repo.transact(fn ->
      with %{users: users} <- Projection.lock(key),
           {:ok, members} <- Projection.members(key) do
        if members == users, do: {:ok, :pass}, else: request_key(key)
      else
        nil -> {:ok, :pass}
        {:error, _} = error -> error
      end
    end)
  end

  defp request_key(key) do
    case Repo.one(select(Projection.batch_query(key), [b], b.batch_id)) do
      nil ->
        available_at = DateTime.add(DateTime.utc_now(), @window_ms, :millisecond)
        batch = %{key | batch_id: Ecto.UUID.generate(), available_at: available_at}

        multi =
          Multi.new()
          |> Jobs.schedule_member_preview(batch.batch_id, available_at)
          |> Multi.insert(:batch, fn %{job: job} ->
            Ecto.Changeset.change(batch, job_id: job.id)
          end)
          |> Cache.invalidate(batch, :pending)

        with {:ok, :pass} <- commit(multi), do: requested(batch.batch_id)

      batch_id ->
        requested(batch_id)
    end
  end

  defp requested(batch_id) do
    :telemetry.execute([:groupher, :cms, :member_preview, :requested], %{count: 1}, %{
      batch_id: batch_id
    })

    {:ok, :pending}
  end

  @doc "Refreshes a due batch from currently committed facts and invalidates even an unchanged list."
  def refresh(batch_id) do
    with_batch(batch_id, fn projection, batch ->
      if DateTime.before?(DateTime.utc_now(), batch.available_at) do
        {:ok, :early}
      else
        with {:ok, members} <- Projection.members(batch) do
          Multi.new()
          |> update_preview(projection, members)
          |> Multi.delete(:batch, batch)
          |> Cache.invalidate(batch, :refreshed)
          |> commit()
        end
      end
    end)
  end

  defp update_preview(multi, %{users: users}, users), do: multi

  defp update_preview(multi, row, members) do
    updates = [
      set: [
        {row.latest, Enum.map(members, &Map.from_struct/1)},
        {:updated_at, DateTime.utc_now(:second)}
      ],
      inc: [{row.revision, 1}]
    ]

    Multi.update_all(multi, :projection, from(p in row.schema, where: p.id == ^row.id), updates)
  end

  @doc "Re-enqueues a bounded page of due batches whose original job can no longer run."
  def recover do
    from(b in MemberPreviewBatch,
      left_join: j in Oban.Job,
      on: j.id == b.job_id,
      where:
        b.available_at <= ^DateTime.utc_now() and (is_nil(j.id) or j.state in @terminal_states),
      order_by: [b.available_at, b.id],
      limit: 100,
      select: b.batch_id
    )
    |> Repo.all(prefix: Jobs.member_preview_job_prefix())
    |> run_each(fn id -> with_batch(id, &replace_abandoned/2) end)
  end

  defp replace_abandoned(_projection, batch) do
    case Repo.get(Oban.Job, batch.job_id, prefix: Jobs.member_preview_job_prefix()) do
      %{state: state} when state not in @terminal_states ->
        {:ok, :pass}

      _ ->
        id = Ecto.UUID.generate()

        Multi.new()
        |> Jobs.schedule_member_preview(id, batch.available_at)
        |> Multi.update(:batch, fn %{job: job} ->
          Ecto.Changeset.change(batch, batch_id: id, job_id: job.id)
        end)
        |> commit()
    end
  end

  defp with_batch(id, callback) do
    Repo.transact(fn ->
      with %MemberPreviewBatch{} = key <- Repo.get_by(MemberPreviewBatch, batch_id: id),
           projection = Projection.lock(key),
           %MemberPreviewBatch{} = batch <-
             Repo.one(from(b in MemberPreviewBatch, where: b.batch_id == ^id, lock: "FOR UPDATE")) do
        if is_nil(projection), do: Repo.delete(batch), else: callback.(projection, batch)
      else
        nil -> {:ok, :pass}
      end
    end)
  end

  @doc "Refreshes persisted lists containing the changed account; membership stays fact-owned."
  def profile_changed(%{id: user_id}) do
    [
      {:article_id, :upvote},
      {:article_id, :collect},
      {:article_id, :emotion},
      {:comment_id, :upvote},
      {:comment_id, :emotion}
    ]
    |> run_each(fn {target, type} ->
      profile_pages(user_id, target, type, 0)
    end)
  end

  # Bound memory for prolific accounts. Recheck the displayed list under its physical
  # lock, including a worker which was publishing the old profile when this edit committed.
  defp profile_pages(user_id, target, type, after_id) do
    schema = Projection.facts(target, type)

    query =
      from(f in schema,
        where: f.user_id == ^user_id and f.id > ^after_id,
        order_by: f.id,
        limit: 100,
        select: %{id: f.id, target_id: field(f, ^target)}
      )

    query = if type == :emotion, do: select_merge(query, [f], %{emotion: f.emotion}), else: query
    rows = Repo.all(query)

    with {:ok, _} <-
           run_each(rows, fn row ->
             key =
               struct!(MemberPreviewBatch, [
                 {target, row.target_id},
                 {:type, type},
                 {:emotion, Map.get(row, :emotion)}
               ])

             Repo.transact(fn -> refresh_profile(key, user_id) end)
           end) do
      if length(rows) == 100 do
        profile_pages(user_id, target, type, List.last(rows).id)
      else
        {:ok, :pass}
      end
    end
  end

  defp refresh_profile(key, user_id) do
    case Projection.lock(key) do
      %{users: users} ->
        if Enum.any?(users, &(&1.id == user_id)), do: request_key(key), else: {:ok, :pass}

      nil ->
        {:ok, :pass}
    end
  end

  defp commit(multi) do
    case Repo.transact(multi) do
      {:ok, _changes} -> {:ok, :pass}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  defp run_each(items, fun) do
    Enum.reduce_while(items, {:ok, :pass}, fn item, _ ->
      case fun.(item) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end
