defmodule GroupherServer.CMS.Import.DocAssets do
  @moduledoc """
  Docs 图片的私有暂存及版本引用授权。先登记对象身份，再在事务外写入 Hub。
  只有通过当前计划、来源摘要和目标校验的资源才能在 Writer 事务内绑定正文。

      授权上传 -> 暂存私有对象 -> 提交时绑定文章 -> 按版本授权读取
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Assets.{DocImageRead, DocImages, Upload}
  alias CMS.Import.{Datasets, Jobs, Model.Job, Plans, Staging.Input}
  alias CMS.Import.Model.Job.Target
  alias CMS.Model.{Article, Community, CommunityAsset}

  defmodule Resource do
    @moduledoc """
    记录任务版本、目标和来源图片键。对象键只用于内部存储，公开引用用于已授权的正文位置。

        上传登记 -> 暂存回执 -> 正文绑定或过期清理
    """

    use Ecto.Schema

    @schema_prefix "cms"
    @timestamps_opts [type: :utc_datetime]
    schema "doc_import_assets" do
      field(:job_id, :integer)
      field(:actor_id, :integer)
      field(:community_id, :integer)
      field(:plan_revision, :integer)
      field(:target_key, :string)
      field(:content_key, :string)
      field(:asset_key, :string)
      field(:digest, :string)
      field(:object_key, Ecto.UUID)
      field(:public_ref, :string)
      field(:mime_type, :string)
      field(:size_bytes, :integer)
      field(:status, Ecto.Enum, values: [:uploading, :staged, :bound, :discarded])
      field(:article_id, Ecto.UUID)
      field(:asset_id, :integer)
      field(:expires_at, :utc_datetime)
      timestamps()
    end
  end

  @doc "访问正文只允许已绑定到同一篇 Doc 的私有图片。"
  def authorize_ref(
        %CommunityAsset{
          storage: "docs-private",
          requires_reader_access: true,
          thread: :doc,
          status: :active,
          asset_type: :image
        } = asset,
        %{article_id: article_id}
      )
      when is_binary(article_id) and is_binary(asset.storage_key) and
             is_binary(asset.content_hash) and
             is_binary(asset.mime_type) do
    allowed =
      Repo.exists?(
        from(r in Resource,
          join: a in Article,
          on: a.id == r.article_id and a.thread == :doc,
          where:
            r.status == :bound and r.article_id == ^article_id and r.asset_id == ^asset.id and
              r.community_id == ^asset.community_id and r.digest == ^asset.content_hash and
              r.object_key == ^asset.storage_key and r.public_ref == ^asset.public_ref and
              r.size_bytes == ^asset.size_bytes and
              r.mime_type == ^asset.mime_type
        )
      )

    if allowed, do: {:ok, :pass}, else: {:error, :doc_image_unavailable}
  end

  def authorize_ref(_, _), do: {:error, :doc_image_unavailable}

  defdelegate read(site, actor, article_id, version, ref), to: DocImageRead

  @doc "原图请求读取之前检查当前单元、调用方和资源身份。"
  def authorize_upload(principal, input) do
    Repo.transact(fn ->
      with {:ok, _} <- authorized_source(principal, input), do: {:ok, :pass}
    end)
  end

  @doc "存储请求只在事务外执行，写入后重新复核领取身份和权限。"
  def stage(principal, input, bytes) do
    with false <- Repo.in_transaction?(),
         {:ok, metadata} <- DocImages.metadata(bytes),
         {:ok, resource} <-
           Repo.transact(fn ->
             with {:ok, {job, digest}} <- authorized_source(principal, input),
                  true <- digest == metadata.digest,
                  {:ok, row} <-
                    reserve(job, input.target_key, input.content_key, input.asset_key, metadata) do
               prepare_upload(row, metadata)
             else
               false -> {:error, :import_proof_invalid}
               error -> error
             end
           end),
         {:ok, :stored} <- store_image(resource, bytes),
         {:ok, confirmed} <-
           Repo.transact(fn ->
             with {:ok, {job, digest}} <- authorized_source(principal, input),
                  true <- job.id == resource.job_id and digest == resource.digest,
                  %Resource{} = current <-
                    Repo.one(from(r in Resource, where: r.id == ^resource.id, lock: "FOR UPDATE")) do
               case current.status do
                 :uploading -> Repo.update(Ecto.Changeset.change(current, status: :staged))
                 state when state in [:staged, :bound] -> {:ok, current}
                 _ -> {:error, :import_intent_conflict}
               end
             else
               {:error, _} = error -> error
               _ -> {:error, :import_intent_conflict}
             end
           end) do
      {:ok, Map.take(confirmed, [:public_ref, :digest, :size_bytes])}
    else
      true -> {:error, :transaction_required}
      error -> error
    end
  end

  defp authorized_source(
         principal,
         %{target_key: target, content_key: content, asset_key: key} = input
       )
       when is_binary(target) and is_binary(content) and is_binary(key) do
    with {:ok, identity} <- Input.resume(Map.drop(input, [:target_key, :content_key, :asset_key])),
         {:ok,
          %{
            job: job,
            unit: unit,
            dataset: dataset,
            plan: plan,
            actor: actor,
            community: site,
            targets: targets
          }} <-
           Jobs.lock_unit(principal, identity),
         true <- target in unit["targetKeys"],
         %Target{} = selected <- Enum.find(targets, &(&1.target_key == target)),
         {:ok, :pass} <- check_target(site, actor, selected),
         true <-
           Enum.any?(plan["operations"], fn op ->
             op["targetKey"] == target and op["contentKey"] == content and
               op["nodeType"] == "page" and op["contentDecision"] in ["create", "update"] and
               op["decision"] != "skip" and is_nil(op["conflict"])
           end),
         %{"assetKeys" => keys} <- Enum.find(dataset["contents"], &(&1["contentKey"] == content)),
         true <- key in keys,
         %{"digest" => digest} <- Enum.find(dataset["assets"], &(&1["assetKey"] == key)) do
      {:ok, {job, digest}}
    else
      {:error, _} = error -> error
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp authorized_source(_, _), do: {:error, :import_input_invalid}

  defp prepare_upload(row, metadata) do
    if Map.take(row, Map.keys(metadata)) == metadata do
      {:ok, row}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp store_image(%Resource{status: :uploading} = row, bytes), do: DocImages.put(row, bytes)
  defp store_image(_, _), do: {:ok, :stored}

  defp admitted(%Job{hash_id: nil}, _, _, _), do: {:error, :import_job_not_found}

  defp admitted(job, actor, target_key, content_key) do
    with {:ok, site} <- Jobs.admit(%Community{id: job.community_id}, actor),
         {:ok, current} <- Jobs.lock_owned(job.community_id, actor.id, job.hash_id),
         true <-
           current.id == job.id and current.plan_revision == job.plan_revision and
             current.dataset_digest == job.dataset_digest and
             current.status in [:processing, :applying],
         true <- DateTime.compare(current.expires_at, DateTime.utc_now(:second)) == :gt,
         %Target{} = target <-
           Repo.get_by(Target,
             job_id: current.id,
             plan_revision: current.plan_revision,
             target_key: target_key,
             community_id: site.id
           ),
         {:ok, :pass} <- check_target(site, actor, target),
         {:ok, {plan, _}} <- Plans.frozen(current),
         true <- plan["conflicts"] == [],
         [operation] <-
           Enum.filter(plan["operations"], fn op ->
             op["targetKey"] == target_key and op["contentKey"] == content_key and
               op["nodeType"] == "page" and op["contentDecision"] in ["create", "update"] and
               op["decision"] != "skip" and is_nil(op["conflict"])
           end) do
      {:ok, {current, operation}}
    else
      {:error, _} = error -> error
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp check_target(site, actor, %Target{collection_id: nil, new_collection_spec: spec})
       when is_map(spec) do
    with {:ok, _} <-
           CMS.Gate.check_community_workflow_in_transaction(actor, :docs_queue_configure, site) do
      {:ok, :pass}
    end
  end

  defp check_target(site, actor, %Target{collection_id: id}) do
    with {:ok, selected} <- CMS.Docs.Collections.target(site, id),
         {:ok, _} <-
           CMS.Gate.check_community_workflow_in_transaction(actor, :manage_docs, selected) do
      {:ok, :pass}
    end
  end

  defp reserve(job, target_key, content_key, asset_key, metadata) do
    identity = [
      job_id: job.id,
      plan_revision: job.plan_revision,
      target_key: target_key,
      content_key: content_key,
      asset_key: asset_key
    ]

    case Repo.get_by(Resource, identity) do
      nil ->
        attrs = %{
          actor_id: job.actor_id,
          community_id: job.community_id,
          digest: metadata.digest,
          size_bytes: metadata.size_bytes,
          mime_type: metadata.mime_type,
          public_ref: "asset_" <> Ecto.UUID.generate(),
          object_key: Ecto.UUID.generate(),
          status: :uploading,
          expires_at: job.expires_at
        }

        Repo.insert(struct!(Resource, Map.merge(Map.new(identity), attrs)))

      %Resource{status: status} = row when status in [:uploading, :staged, :bound] ->
        if row.digest == metadata.digest and row.actor_id == job.actor_id and
             row.community_id == job.community_id do
          {:ok, row}
        else
          {:error, :import_intent_conflict}
        end

      _ ->
        {:error, :import_intent_conflict}
    end
  end

  @doc "在 Writer 事务内绑定先前暂存的图片，返回 assetKey 到稳定引用的映射。"
  def bind(%Job{} = job, actor, target_key, content_key, article_id, asset_keys)
      when is_list(asset_keys) do
    keys = Enum.uniq(asset_keys)

    with true <- Repo.in_transaction?(),
         {:ok, {current, operation}} <- admitted(job, actor, target_key, content_key),
         true <- operation["contentDecision"] == "create" or operation["articleId"] == article_id,
         %Article{thread: :doc} = article <- Repo.get(Article, article_id),
         %Community{} = community <-
           Repo.one(
             from(c in Community,
               where: c.id == ^job.community_id,
               lock: "FOR UPDATE"
             )
           ),
         {:ok, _} <-
           CMS.Gate.Access.Check.with_authorized_article_binding(
             actor,
             :edit,
             {community, article},
             fn _ -> {:ok, :pass} end
           ),
         rows <-
           Repo.all(
             from(r in Resource,
               where:
                 r.job_id == ^current.id and r.plan_revision == ^current.plan_revision and
                   r.target_key == ^target_key and r.content_key == ^content_key and
                   r.asset_key in ^keys and r.community_id == ^community.id and
                   r.actor_id == ^actor.id,
               order_by: r.id,
               lock: "FOR UPDATE"
             )
           ),
         true <- length(rows) == length(keys),
         {:ok, :pass} <- verify_resources(current, content_key, rows),
         bytes = Enum.sum(for r <- rows, r.status == :staged, do: r.size_bytes),
         {:ok, :pass} <- Upload.ensure_capacity(community.id, bytes) do
      Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, refs} ->
        with {:ok, asset} <- bind_resource(row, article_id) do
          {:cont, {:ok, Map.put(refs, row.asset_key, asset.public_ref)}}
        else
          error -> {:halt, error}
        end
      end)
    else
      {:error, _} = error -> error
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp verify_resources(job, content_key, rows) do
    with {:ok, {manifest, _}} <- Datasets.read(job),
         %{"assetKeys" => keys} <-
           Enum.find(manifest["contents"], &(&1["contentKey"] == content_key)) do
      digests = Map.new(manifest["assets"], &{&1["assetKey"], &1["digest"]})
      actual = Map.new(rows, &{&1.asset_key, &1.digest})
      expected = Map.take(digests, keys)

      if actual == expected and map_size(actual) == length(Enum.uniq(keys)) do
        {:ok, :pass}
      else
        {:error, :import_proof_invalid}
      end
    else
      _ -> {:error, :import_proof_invalid}
    end
  end

  defp bind_resource(%Resource{status: :bound, article_id: article_id} = row, article_id) do
    with %CommunityAsset{status: :active} = asset <- Repo.get(CommunityAsset, row.asset_id),
         {:ok, :pass} <- authorize_ref(asset, %{article_id: article_id}) do
      {:ok, asset}
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp bind_resource(%Resource{status: :staged} = row, article_id) do
    ref = row.public_ref

    attrs = %{
      community_id: row.community_id,
      uploader_id: row.actor_id,
      thread: :doc,
      asset_type: :image,
      url: "/api/docs/assets/" <> ref,
      public_ref: ref,
      storage: "docs-private",
      storage_key: row.object_key,
      mime_type: row.mime_type,
      content_hash: row.digest,
      size_bytes: row.size_bytes
    }

    with {:ok, asset} <-
           %CommunityAsset{}
           |> CommunityAsset.changeset(attrs)
           |> Ecto.Changeset.put_change(:requires_reader_access, true)
           |> Repo.insert(),
         {:ok, _} <-
           Repo.update(
             Ecto.Changeset.change(row,
               status: :bound,
               asset_id: asset.id,
               article_id: article_id
             )
           ) do
      {:ok, asset}
    end
  end

  defp bind_resource(_, _), do: {:error, :import_intent_conflict}

  @doc "有界回收取消、终止或过期任务未绑定的私有对象。失败保留持久化清理意图。"
  def cleanup_expired do
    now = DateTime.utc_now(:second)

    jobs =
      Repo.all(
        from(r in Resource,
          join: job in Job,
          on: job.id == r.job_id,
          where:
            r.status != :bound and
              (job.status in [:cancelled, :expired, :completed] or
                 (job.status == :failed and not job.retryable) or job.expires_at <= ^now),
          group_by: job.id,
          order_by: [asc: min(r.updated_at), asc: job.id],
          limit: 20,
          select: job.id
        )
      )

    results = Enum.map(jobs, &cleanup(%Job{id: &1}))
    {:ok, %{checked: length(jobs), failed: Enum.count(results, &match?({:error, _}, &1))}}
  end

  @doc "持久化弃用状态后在事务外重试对象清理，已绑定版本始终保留。"
  def cleanup(%Job{id: id}) do
    with false <- Repo.in_transaction?(),
         {:ok, rows} <-
           Repo.transact(fn ->
             job = Repo.one(from(j in Job, where: j.id == ^id, lock: "FOR UPDATE"))

             if job &&
                  (job.status in [:cancelled, :expired, :completed] or
                     (job.status == :failed and not job.retryable) or
                     DateTime.compare(job.expires_at, DateTime.utc_now(:second)) != :gt) do
               ids =
                 Repo.all(
                   from(r in Resource,
                     where: r.job_id == ^id and r.status != :bound,
                     order_by: [asc: r.updated_at, asc: r.id],
                     limit: 100,
                     select: r.id
                   )
                 )

               query = from(r in Resource, where: r.id in ^ids and r.status != :bound)

               Repo.update_all(query,
                 set: [status: :discarded, updated_at: DateTime.utc_now(:second)]
               )

               {:ok, Repo.all(query)}
             else
               {:error, :import_job_not_ready}
             end
           end) do
      Enum.reduce_while(rows, {:ok, :pass}, fn row, _ ->
        case DocImages.delete(row) do
          {:ok, :deleted} ->
            Repo.delete_all(
              from(r in Resource, where: r.id == ^row.id and r.status == :discarded)
            )

            {:cont, {:ok, :pass}}

          error ->
            {:halt, error}
        end
      end)
    else
      true -> {:error, :import_input_invalid}
      error -> error
    end
  end
end
