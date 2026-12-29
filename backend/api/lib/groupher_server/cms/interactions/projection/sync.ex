defmodule GroupherServer.CMS.Interactions.Projection.Sync do
  @moduledoc """
  举报计数仍归既有审核合同；普通公开互动由独立可靠发布消费。

      Report Fact -> restricted report count
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Artiment.Matcher
  alias CMS.Interactions.ErrorCat

  @doc "同步已发生的举报变化。"
  def add_report(target, _actor), do: change(target, 1)

  @doc "同步已发生的取消举报变化。"
  def remove_report(target, _actor), do: change(target, -1)

  defp change(target, delta) do
    with {:ok, info} <- Matcher.match_interaction(target) do
      schema = info.reaction_info_model
      key = info.foreign_key
      now = DateTime.utc_now(:second)

      conflict =
        if key == :article_id,
          do: {:unsafe_fragment, "(article_id) WHERE article_id IS NOT NULL"},
          else: [key]

      Repo.insert_all(schema, [%{key => target.id, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: conflict
      )

      query =
        from(r in schema,
          where: field(r, ^key) == ^target.id and r.reports_count + ^delta >= 0,
          select: r.id
        )

      case Repo.update_all(query, inc: [reports_count: delta], set: [updated_at: now]) do
        {1, [id]} -> {:ok, %{id: id}}
        _ -> {:error, ErrorCat.projection_not_updated()}
      end
    end
  end
end
