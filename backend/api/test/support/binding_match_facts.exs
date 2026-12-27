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
        append(instance, revision, type, operation_ref, operation_index)
        {:ok, revision}
      else
        nil -> {:error, :binding_unavailable}
        {:error, _} = error -> error
      end
    end)
  end

  @max_instances 32

  def record_taxonomy(tag, operation_ref, change) do
    Repo.transact(fn ->
      locked = from(t in CommunityTag, where: t.id == ^tag.id, lock: "FOR UPDATE")

      with %CommunityTag{} = current <- Repo.one(locked),
           {:ok, instances} <- affected_instances(current),
           {:ok, steps} <- reserve_steps(instances, operation_ref),
           {:ok, _} <- change.() do
        revisions =
          for {instance, revision} <- steps do
            append(instance, revision, "tags", operation_ref, 0)
            {instance.id, revision}
          end

        {:ok, revisions}
      else
        nil -> {:error, :unknown_tag}
        {:error, _} = error -> error
      end
    end)
  end

  defp affected_instances(tag) do
    instances =
      Repo.all(
        from(i in BindingInstance,
          join: a in ArticleBindingTag,
          on: a.article_binding_id == i.physical_binding_id,
          where:
            a.tag_id == ^tag.id and i.community_id == ^tag.community_id and is_nil(i.closed_at),
          order_by: [asc: i.id],
          limit: ^(@max_instances + 1),
          lock: "FOR UPDATE"
        )
      )

    cond do
      instances == [] -> {:error, :no_affected_instance}
      length(instances) > @max_instances -> {:error, :scope_limit}
      true -> {:ok, instances}
    end
  end

  defp reserve_steps(instances, operation_ref) do
    Enum.reduce_while(instances, {:ok, []}, fn instance, {:ok, acc} ->
      case next_revision(instance.id, "tags", operation_ref, 0) do
        {:ok, revision} -> {:cont, {:ok, [{instance, revision} | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp append(instance, revision, type, operation_ref, operation_index) do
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
  end

  def interval(_, _, _, :unverified), do: {:pending, :coverage_unverified}

  def interval(rows, first, last, :isolated) do
    ordered = rows |> Enum.uniq() |> Enum.sort_by(& &1.revision)

    case ordered do
      [%__MODULE__{revision: 1, type: "baseline", instance_id: id} | rest]
      when first == 1 and is_integer(id) and id > 0 and length(ordered) == last ->
        if Enum.all?(Enum.with_index(rest, 2), fn {fact, expected} ->
             fact.instance_id == id and fact.revision == expected and fact.type != "baseline"
           end) do
          {:ok, ordered}
        else
          {:pending, :history_gap}
        end

      _ ->
        {:pending, :history_gap}
    end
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
