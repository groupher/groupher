defmodule GroupherServer.CMS.Interactions.MemberPreviews.AsyncPreview do
  @moduledoc """
  独立刷新互动成员预览，确认实际捕获的请求代次。

      Preview progress -> current Fact top five -> MemberPreview -> generation confirmation
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Projection.AsyncFacts
  alias CMS.Interactions.Model.{ConsumerProgress, MemberPreview}
  alias CMS.Outbox.InteractionProgress

  @consumer "preview"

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

  @doc "恢复过期领取并刷新一批目标，单项失败独立登记。"
  def run do
    with {:ok, _} <- InteractionProgress.recover(@consumer),
         {:ok, claims} <- InteractionProgress.claim(@consumer) do
      {:ok, Enum.map(claims, &consume/1)}
    end
  end

  defp consume(claim) do
    result =
      try do
        Repo.transact_result(fn ->
          with {:ok, current} <- InteractionProgress.lock(claim) do
            publish(current)
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :preview_sql_failure}
      end

    case result do
      {:ok, status} -> status
      {:error, code} when is_atom(code) -> InteractionProgress.fail(claim, code)
      {:error, _reason} -> InteractionProgress.fail(claim, :preview_publication_failed)
    end
  end

  defp publish(%ConsumerProgress{} = current) do
    dim = AsyncFacts.dimension(current.target_type, current.type, current.emotion)
    id = AsyncFacts.id(dim, current.target_ref)

    if Repo.exists?(from(a in AsyncFacts.live_query(dim), where: a.id == ^id)) do
      members =
        Repo.all(
          from(f in dim.fact,
            where: field(f, ^dim.field) == ^id,
            order_by: [desc: f.inserted_at, desc: f.id],
            limit: 5,
            select: f.user_id
          )
        )

      with {:ok, _} <- save_preview(dim, id, members),
           {:ok, :registered} <-
             InteractionProgress.request_preview_cache(
               [Map.from_struct(current)],
               :published,
               DateTime.utc_now(:second)
             ),
           {:ok, :confirmed} <- InteractionProgress.confirm(current, current.requested) do
        {:ok, :published}
      end
    else
      terminate(current)
    end
  end

  defp save_preview(dim, id, members) do
    now = DateTime.utc_now(:second)
    keys = [{dim.field, id}, type: dim.type, emotion: dim.emotion]

    case Repo.get_by(MemberPreview, keys) do
      nil ->
        attrs =
          Map.merge(Map.new(keys), %{
            target_type: dim.target_type,
            members: members,
            revision: 1,
            updated_at: now
          })

        Repo.insert(struct(MemberPreview, attrs))

      %MemberPreview{members: ^members} = row ->
        {:ok, row}

      row ->
        Repo.update(
          Ecto.Changeset.change(row,
            members: members,
            revision: row.revision + 1,
            updated_at: now
          )
        )
    end
  end

  defp terminate(current) do
    now = DateTime.utc_now(:second)

    case Repo.update_all(from(p in ConsumerProgress, where: p.id == ^current.id),
           set: [
             status: :terminated,
             applied: current.requested,
             oldest_pending_at: nil,
             lease_until: nil,
             updated_at: now
           ]
         ) do
      {1, _} -> {:ok, :terminated}
      _ -> {:error, :interaction_progress_missing}
    end
  end
end
