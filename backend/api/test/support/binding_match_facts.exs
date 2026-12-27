defmodule GroupherServer.Test.BindingMatchFacts do
  @moduledoc """
  隔离夹具在实例行锁内执行真实变更并记录当前标签。只有完整记录的试验区间可比较。
  """

  use Ecto.Schema

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBindingTag, ArticlePublic, BindingInstance, CommunityTag}

  @schema_prefix "cms"
  @primary_key false

  schema "binding_match_facts" do
    field(:instance_id, :integer, primary_key: true)
    field(:revision, :integer, primary_key: true)
    field(:operation_ref, Ecto.UUID)
    field(:operation_index, :integer)
    field(:type, :string)
    field(:occurred_at, :utc_datetime)
    field(:snapshot_id, Ecto.UUID)
    field(:tags, {:array, :map})
  end

  def record(resource, type, operation_ref, operation_index, change) do
    Repo.transact(fn ->
      instance =
        Repo.one(
          from(i in BindingInstance,
            where:
              i.id == ^resource.scope_ref and i.article_id == ^resource.article_id and
                i.community_ref == ^resource.community_ref and is_nil(i.closed_at),
            lock: "FOR UPDATE"
          )
        )

      with %BindingInstance{} <- instance,
           {:ok, revision} <- next_revision(instance.id, type, operation_ref, operation_index),
           {:ok, _} <- change.() do
        tags =
          Repo.all(
            from(a in ArticleBindingTag,
              join: t in CommunityTag,
              on: t.id == a.tag_id,
              where: a.article_binding_id == ^instance.physical_binding_id,
              order_by: [asc: t.id],
              select: {t.id, t.slug}
            )
          )

        snapshot = Repo.get!(ArticlePublic, instance.article_id).snapshot_id

        attrs = %{
          instance_id: instance.id,
          revision: revision,
          operation_ref: operation_ref,
          operation_index: operation_index,
          type: type,
          occurred_at: DateTime.utc_now(:second),
          snapshot_id: snapshot,
          tags: Enum.map(tags, fn {id, slug} -> %{"id" => id, "slug" => slug} end)
        }

        Repo.insert!(struct!(__MODULE__, attrs))
        {:ok, revision}
      else
        nil -> {:error, :binding_unavailable}
        {:error, _} = error -> error
      end
    end)
  end

  def interval(_, _, _, :unverified), do: {:pending, :coverage_unverified}

  def interval(rows, first, last, :isolated) do
    ordered = rows |> Enum.uniq() |> Enum.sort_by(&hd/1)

    complete? =
      first > 0 and first <= last and length(ordered) == last - first + 1 and
        Enum.all?(Enum.with_index(ordered, first), fn {[revision | _], expected} ->
          revision == expected
        end)

    if complete?, do: {:ok, ordered}, else: {:pending, :history_gap}
  end

  defp next_revision(id, type, operation, index) do
    current = from(f in __MODULE__, where: f.instance_id == ^id)

    duplicate =
      from(f in current, where: f.operation_ref == ^operation and f.operation_index == ^index)

    case Repo.one(from(f in current, order_by: [desc: f.revision], limit: 1)) do
      nil when type == "baseline" ->
        {:ok, 1}

      nil ->
        {:error, :baseline_missing}

      %{type: "closed"} ->
        {:error, :binding_closed}

      _ when type == "baseline" ->
        {:error, :baseline_exists}

      %{revision: revision} ->
        if Repo.exists?(duplicate), do: {:error, :duplicate_step}, else: {:ok, revision + 1}
    end
  end
end
