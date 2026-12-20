defmodule GroupherServer.CMS.Interactions.MemberPreviews.AsyncPreview do
  @moduledoc """
  独立刷新 Post 点赞成员预览，确认实际捕获的请求代次。

      Preview progress -> current Fact top five -> MemberPreview -> generation confirmation
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, ArticleUpvote}
  alias CMS.Interactions.Model.{ConsumerProgress, MemberPreview}
  alias CMS.Outbox.InteractionProgress

  @consumer "preview"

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

  defp publish(
         %ConsumerProgress{
           target_type: "article",
           type: "upvote",
           emotion: "fixed",
           target_ref: id
         } = current
       ) do
    if Repo.exists?(from(a in Article, where: a.id == ^id)) do
      members =
        Repo.all(
          from(f in ArticleUpvote,
            where: f.article_id == ^id,
            order_by: [desc: f.inserted_at, desc: f.id],
            limit: 5,
            select: f.user_id
          )
        )

      with {:ok, _} <- save_preview(id, members),
           {:ok, :confirmed} <- InteractionProgress.confirm(current, current.requested) do
        {:ok, :published}
      end
    else
      terminate(current)
    end
  end

  defp publish(_current), do: {:error, :unsupported_preview_target}

  defp save_preview(id, members) do
    now = DateTime.utc_now(:second)

    case Repo.get_by(MemberPreview, article_id: id, type: "upvote", emotion: "fixed") do
      nil ->
        Repo.insert(%MemberPreview{
          article_id: id,
          target_type: "article",
          type: "upvote",
          emotion: "fixed",
          members: members,
          revision: 1,
          updated_at: now
        })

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
