defmodule GroupherServer.CMS.Interactions.MemberPreviews.AsyncPreview do
  @moduledoc """
  独立刷新互动成员预览，确认实际捕获的请求代次。

      Preview progress -> current Fact top five -> MemberPreview -> generation confirmation
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Projection.AsyncFacts
  alias CMS.Interactions.Model.{ConsumerProgress, MemberPreview}
  alias CMS.Outbox.{InteractionProgress, InteractionWork}

  @consumer "preview"
  @publication_batch_size 8

  @doc "登记明确的目标维度修复；不附带用户行为。"
  def schedule(target_ref, {target_type, type, emotion}) do
    now = DateTime.utc_now(:second)

    row = %{
      consumer: @consumer,
      target_type: target_type,
      target_ref: target_ref,
      type: type,
      emotion: emotion,
      scope_ref: "stable",
      requested: 1,
      oldest_pending_at: now,
      available_at: now,
      inserted_at: now,
      updated_at: now
    }

    conflict =
      from(p in ConsumerProgress,
        where: p.status != :terminated,
        update: [
          inc: [requested: 1],
          set: [oldest_pending_at: coalesce(p.oldest_pending_at, ^now), updated_at: ^now]
        ]
      )

    case Repo.insert_all(ConsumerProgress, [row],
           conflict_target: [:consumer, :target_type, :target_ref, :type, :emotion, :scope_ref],
           on_conflict: conflict
         ) do
      {1, _} -> {:ok, :scheduled}
      _ -> {:error, :deleted_target}
    end
  end

  @doc "判断是否存在合格目标或到期租约。"
  def pending? do
    now = DateTime.utc_now(:second)

    Repo.exists?(
      from(p in ConsumerProgress,
        where:
          p.consumer == ^@consumer and
            ((p.status == :pending and p.requested > p.applied and p.available_at <= ^now) or
               (p.status == :claimed and p.lease_until <= ^now))
      )
    )
  end

  @doc "恢复过期领取，并按同一互动维度集合发布，失败拆批隔离。"
  def run do
    with {:ok, claims} <- InteractionWork.take(:progress, @consumer, 25, 25) do
      outcomes =
        claims
        |> Enum.sort_by(fn p ->
          {is_nil(p.oldest_pending_at),
           p.oldest_pending_at && DateTime.to_unix(p.oldest_pending_at), p.id}
        end)
        |> AsyncFacts.ordered_groups()
        |> Enum.flat_map(fn {key, group} ->
          group |> Enum.chunk_every(@publication_batch_size) |> Enum.flat_map(&consume(&1, key))
        end)

      {:ok, outcomes}
    end
  end

  if Application.compile_env(:groupher_server, :env) == :test do
    @doc "只发布指定测试夹具的互动预览。"
    def run_target(type, ref) do
      with {:ok, claims} <- InteractionProgress.claim_preview_target(@consumer, type, ref) do
        {:ok,
         Enum.flat_map(AsyncFacts.ordered_groups(claims), fn {key, group} ->
           consume(group, key)
         end)}
      end
    end
  end

  defp consume(claims, key) do
    result =
      try do
        Repo.transact_result(fn ->
          now = DateTime.utc_now(:second)

          with {:ok, current} <- lock_batch(claims, now),
               {:ok, _} <- InteractionWork.check_progress(covered(claims, current)) do
            publish(current, key, now)
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :preview_sql_failure}
      end

    case result do
      {:ok, outcomes} ->
        outcomes

      {:error, reason} when length(claims) == 1 ->
        code = if is_atom(reason), do: reason, else: :preview_publication_failed
        [InteractionProgress.fail(hd(claims), code)]

      {:error, _reason} ->
        {left, right} = Enum.split(claims, div(length(claims), 2))
        consume(left, key) ++ consume(right, key)
    end
  end

  defp covered(claims, current) do
    by_id = Map.new(claims, &{&1.id, &1})
    Enum.map(current, &{Map.fetch!(by_id, &1.id), &1})
  end

  defp lock_batch(claims, now) do
    identities = Enum.map(claims, &Map.take(&1, [:id, :claim_generation]))

    rows =
      Repo.all(
        from(p in ConsumerProgress,
          join: v in values(identities, %{id: :integer, claim_generation: :integer}),
          on: p.id == v.id and p.claim_generation == v.claim_generation,
          where: p.status == :claimed and p.lease_until > ^now,
          order_by: p.target_ref,
          lock: "FOR UPDATE"
        )
      )

    if length(rows) == length(claims) do
      {:ok, rows}
    else
      {:error, :stale_interaction_progress}
    end
  end

  defp publish(current, {target_type, type, emotion}, now) do
    dim = AsyncFacts.dimension(target_type, type, emotion)
    ids = Enum.map(current, &AsyncFacts.id(dim, &1.target_ref))
    members = members_by_target(dim, ids)

    {live, deleted} =
      Enum.split_with(current, &Map.has_key?(members, AsyncFacts.id(dim, &1.target_ref)))

    with {:ok, _} <- save_previews(dim, members, now),
         {:ok, :registered} <-
           InteractionProgress.request_preview_cache(
             Enum.map(live, &Map.from_struct/1),
             :published,
             now
           ),
         {:ok, _} <- confirm(live, :pending),
         {:ok, _} <- confirm(deleted, :terminated) do
      {:ok, Enum.map(current, fn p -> if p in live, do: :published, else: :terminated end)}
    end
  end

  defp members_by_target(dim, ids) do
    top =
      from(f in dim.fact,
        where: field(f, ^dim.field) == parent_as(:target).id,
        order_by: [desc: f.inserted_at, desc: f.id],
        limit: 5,
        select: %{user_id: f.user_id, inserted_at: f.inserted_at, id: f.id}
      )

    Repo.all(
      from(a in AsyncFacts.live_query(dim),
        as: :target,
        where: a.id in ^ids,
        left_lateral_join: f in subquery(top),
        on: true,
        order_by: [asc: a.id, desc: f.inserted_at, desc: f.id],
        select: {a.id, f.user_id}
      )
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, users} -> {id, Enum.reject(users, &is_nil/1)} end)
  end

  defp save_previews(_dim, members, _now) when map_size(members) == 0, do: {:ok, 0}

  defp save_previews(dim, members, now) do
    ids = Map.keys(members)

    existing =
      Repo.all(
        from(p in MemberPreview,
          where:
            field(p, ^dim.field) in ^ids and p.type == ^dim.type and p.emotion == ^dim.emotion,
          select: {field(p, ^dim.field), p.members}
        )
      )
      |> Map.new()

    rows =
      for {id, users} <- Enum.sort(members), existing[id] != users do
        Map.put(
          %{
            target_type: dim.target_type,
            type: dim.type,
            emotion: dim.emotion,
            members: users,
            revision: 1,
            updated_at: now
          },
          dim.field,
          id
        )
      end

    conflict =
      from(p in MemberPreview,
        update: [
          set: [members: fragment("EXCLUDED.members"), revision: p.revision + 1, updated_at: ^now]
        ]
      )

    target =
      if dim.field == :article_id,
        do: {:unsafe_fragment, "(article_id, type, emotion) WHERE article_id IS NOT NULL"},
        else: {:unsafe_fragment, "(comment_id, type, emotion) WHERE comment_id IS NOT NULL"}

    {count, _} =
      Repo.insert_all(MemberPreview, rows, conflict_target: target, on_conflict: conflict)

    if count == length(rows), do: {:ok, count}, else: {:error, :preview_publication_failed}
  end

  defp confirm([], _status), do: {:ok, 0}

  defp confirm(current, status) do
    now = DateTime.utc_now(:second)
    versions = Enum.map(current, &Map.take(&1, [:id, :claim_generation, :requested]))

    {count, _} =
      Repo.update_all(
        from(p in ConsumerProgress,
          join:
            v in values(versions, %{id: :integer, claim_generation: :integer, requested: :integer}),
          on:
            p.id == v.id and p.claim_generation == v.claim_generation and
              p.requested == v.requested,
          where: p.status == :claimed and p.lease_until > ^now,
          update: [
            set: [
              applied: v.requested,
              status: ^status,
              attempts: 0,
              failure_reason: nil,
              oldest_pending_at: nil,
              lease_until: nil,
              updated_at: ^now
            ]
          ]
        ),
        []
      )

    if count == length(current), do: {:ok, count}, else: {:error, :stale_interaction_progress}
  end
end
