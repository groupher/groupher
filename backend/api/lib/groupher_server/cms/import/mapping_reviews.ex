defmodule GroupherServer.CMS.Import.MappingReviews do
  @moduledoc """
  限制历史身份未核实的来源与集合，禁止用旧路径或摘要直接生成新的同步基线。

      旧映射待复核范围 -> 预览阻断 -> 提交前复核
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.Model.{Connection, Job, MappingDetachment, MappingReview}

  def conflicts(job, targets, units) do
    ids = Enum.flat_map(targets, &List.wrap(&1["existingCollectionId"]))
    pending = pending_collections(job, ids)

    for target <- targets, MapSet.member?(pending, target["existingCollectionId"]) do
      key = target["targetKey"]
      unit = Enum.find(units, &(key in &1["targetKeys"]))

      %{
        "code" => "legacyMappingReview",
        "targetKey" => key,
        "unitId" => unit["unitId"],
        "resolution" => "reviewMapping",
        "sourceCollectionKey" => nil,
        "nodeKey" => nil,
        "contentKey" => nil,
        "path" => nil
      }
    end
  end

  def verify(job, ids) do
    if MapSet.size(pending_collections(job, ids)) == 0 do
      {:ok, :pass}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp pending_collections(_, []), do: MapSet.new()

  defp pending_collections(%Job{} = job, ids) do
    Repo.all(
      from(r in MappingReview,
        join: c in Connection,
        on: c.id == ^job.connection_id and c.community_id == r.community_id,
        left_join: d in MappingDetachment,
        on: d.legacy_mapping_id == r.legacy_mapping_id,
        where:
          is_nil(d.legacy_mapping_id) and r.community_id == ^job.community_id and
            r.collection_id in ^ids and
            r.platform == c.platform and r.source_ref == c.source_ref,
        distinct: true,
        select: r.collection_id
      )
    )
    |> MapSet.new()
  end
end
