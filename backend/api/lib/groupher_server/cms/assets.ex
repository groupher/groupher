defmodule GroupherServer.CMS.Assets do
  @moduledoc """
  Public facade for community assets and article document asset references.

  Assets have two separate responsibilities:

      community_assets
        - one row per uploaded/community-owned resource
        - owns storage metadata and billing bytes

      article_asset_refs
        - many rows per article document
        - records where an asset is used: inline block, cover, attachment

  This split keeps billing independent from article usage. A community asset is
  counted once while it is active, even if no article references it.

  Business position:

      GraphQL resolver / job
        -> CMS facade
        -> Assets
        -> Repo / external boundary
  """

  alias __MODULE__.{
    ApplicationUploads,
    Backfill,
    Commands,
    Deletion,
    ProviderReconciliation,
    Query,
    Refs,
    Upload
  }

  alias GroupherServer.{Accounts, CMS}

  alias Accounts.Model.User
  alias CMS.Model.{Community, CommunityAsset}
  alias Helper.T

  @doc "在事务内可靠登记原对象的删除意图。"
  defdelegate handoff_delete(asset, operation_ref), to: CMS.Assets.Effects, as: :handoff

  @doc "确认前复核删除意图和任务。"
  defdelegate verify_delete(asset, operation_ref), to: CMS.Assets.Effects, as: :verify_handoff

  @doc """
  Lists active assets owned by a community.

  The returned page only includes active, non-deleted rows. Storage usage is not
  derived from article refs; assets remain billable while active even when no
  article currently uses them.

  ## Examples

      CMS.Assets.page(community, %{page: 1, size: 20})
      #=> {:ok, %{entries: assets, total_count: total_count}}

  """
  @spec page(Community.t(), map() | nil, GroupherServer.Pagi.Params.t() | nil) ::
          T.domain_res(T.paged_data())
  def page(%Community{} = community, filter, pagi), do: Query.page(community, filter, pagi)

  @doc """
  Returns storage usage for active assets in one community.

  `storage_bytes` is the sum of `community_assets.size_bytes`; repeated article
  references do not multiply the stored bytes.

  ## Examples

      CMS.Assets.usage(community)
      #=> {:ok, %{asset_count: 3, storage_bytes: 8192}}

  """
  @spec usage(Community.t()) :: T.domain_res(map())
  def usage(%Community{} = community), do: Query.usage(community)

  @doc """
  Returns asset filter stats and community storage quota.

  Thread stats are based on `community_assets.thread` ownership. Article refs
  remain only the delete/detail usage projection.
  """
  @spec stats(Community.t(), map() | nil) :: T.domain_res(map())
  def stats(%Community{} = community, filter \\ nil), do: Query.stats(community, filter)

  @doc """
  Lists article document refs for one community asset.

  This is the paged lookup used by the asset-library detail view. The asset must
  belong to the given community and must still be active. Results are filtered
  by the actor's history and draft read scopes.

  ## Examples

      CMS.Assets.refs(community, asset.id, %{page: 1, size: 20}, actor)
      #=> {:ok, %{entries: refs, total_count: total_count}}

  """
  @spec refs(Community.t(), T.id(), GroupherServer.Pagi.Params.t() | nil, User.t()) ::
          T.domain_res(T.paged_data())
  def refs(%Community{} = community, asset_id, pagi, actor) do
    Query.refs(community, asset_id, pagi, actor)
  end

  @doc "Returns the version-owned asset relations for one WorkingCopy or Snapshot body owner."
  @spec content_refs(:working_copy | :snapshot, Ecto.UUID.t()) :: T.domain_res([struct()])

  def content_refs(:working_copy, working_copy_id) do
    {:ok, Refs.working_copy_refs(working_copy_id)}
  end

  def content_refs(:snapshot, snapshot_id), do: {:ok, Refs.snapshot_refs(snapshot_id)}

  @doc """
  Returns the active public-read origin metadata for one asset public ref.

  This read is restricted at the GraphQL layer by server trust. It does not
  return uploader, database ids, permissions, or other dashboard-only details.
  """
  @spec origin_info(String.t()) :: T.domain_res(CommunityAsset.t())
  def origin_info(public_ref), do: Query.origin_info(public_ref)

  @doc "Returns lifecycle-classified usage rows for an asset."
  @spec usages(Community.t(), T.id(), term()) :: T.domain_res([map()])
  def usages(%Community{} = community, asset_id, actor) do
    Query.usages(community, asset_id, actor)
  end

  @doc "Returns counts split into live, draft, historical and trashed usage."
  @spec usage_summary(Community.t(), T.id(), term()) :: T.domain_res(map())
  def usage_summary(%Community{} = community, asset_id, actor) do
    Query.usage_summary(community, asset_id, actor)
  end

  @doc "Rebuilds the version-owned usage fence and writes its completion receipt."
  @spec backfill_usage(Community.t(), keyword()) :: T.domain_res(term())
  def backfill_usage(%Community{} = community, opts \\ []), do: Backfill.run(community, opts)

  @doc """
  Registers an uploaded object into a community asset library.

  The write path deduplicates active assets by URL hash, or by storage identity
  when `storage` and `storage_key` are present. Existing active rows are updated
  with the latest metadata instead of inserting duplicates.

  ## Examples

      CMS.Assets.register_to_community(
        community,
        %{url: url, size_bytes: 1024},
        user,
        command_id
      )
      #=> {:ok, %CommunityAsset{}}

  """
  @spec register_to_community(Community.t(), map(), User.t() | nil, Ecto.UUID.t()) ::
          T.domain_res(CommunityAsset.t())
  def register_to_community(%Community{} = community, attrs, user, command_id) do
    Commands.Register.execute(community, attrs, user, command_id)
  end

  @doc "Promotes one finalized Application Logo using local database writes only."
  def register_from_application_upload(community, upload, user) do
    ApplicationUploads.register(community, upload, user)
  end

  @doc "Requests best-effort deletion for an expired Application Logo object."
  def delete_application_upload_object(upload) do
    Deletion.delete_application_upload_object(upload)
  end

  @doc "Creates a short-lived upload capability for assets-hub."
  @spec create_upload_intent(Community.t(), map(), User.t()) :: T.domain_res(map())
  def create_upload_intent(%Community{} = community, file, %User{} = user) do
    Upload.create_intent(community, file, user)
  end

  @doc "Records a verified assets-hub upload completion."
  @spec complete_upload(map()) :: T.domain_res(CommunityAsset.t())
  def complete_upload(input), do: Upload.complete(input)

  @doc "Creates a Wallpaper generated-image upload capability bound to a Batch target."
  @spec create_generated_upload_intent(Community.t(), map(), User.t()) :: T.domain_res(map())
  def create_generated_upload_intent(%Community{} = community, file, %User{} = user) do
    Upload.create_generated_intent(community, file, user)
  end

  @doc "Soft-deletes generated asset rows after an abandoned Wallpaper Batch."
  @spec delete_generated_assets(Community.t(), [String.t()], keyword()) :: {:ok, :pass}
  def delete_generated_assets(%Community{} = community, public_refs, opts \\ []) do
    Deletion.delete_generated_assets(community, public_refs, opts)
  end

  @doc "Deletes a community asset with the actor and command identity."
  @spec delete(Community.t(), T.id(), User.t(), Ecto.UUID.t()) :: T.domain_res(CommunityAsset.t())
  def delete(%Community{} = community, asset_id, %User{} = user, command_id) do
    Commands.Delete.execute(community, asset_id, user, command_id)
  end

  @doc "Archives a community asset with the actor and command identity."
  def archive(%Community{} = community, asset_id, %User{} = user, command_id) do
    Commands.Archive.execute(community, asset_id, user, command_id)
  end

  @doc "Restores a community asset with the actor and command identity."
  def restore(%Community{} = community, asset_id, %User{} = user, command_id) do
    Commands.Restore.execute(community, asset_id, user, command_id)
  end

  @doc "Replaces one Draft-owned asset use through the Article command boundary."
  @spec replace_use(
          map(),
          map(),
          User.t(),
          Ecto.UUID.t()
        ) :: T.domain_res(map())
  def replace_use(article, attrs, %User{} = user, command_id) do
    Commands.ReplaceUse.execute(article, attrs, user, command_id)
  end

  @doc "Replaces one Draft asset use using its persisted workflow-step operation identity."
  def replace_use_workflow(_article, _attrs, %User{}, _workflow_ref, nil) do
    {:error, :operation_ref_required}
  end

  def replace_use_workflow(article, attrs, %User{} = user, workflow_ref, operation_ref)
      when is_binary(operation_ref) do
    Commands.ReplaceUse.execute_for_workflow(article, attrs, user, workflow_ref, operation_ref)
  end

  def replace_use_workflow(_article, _attrs, %User{}, _workflow_ref) do
    {:error, :operation_ref_required}
  end

  @doc "Lists old, unreferenced assets eligible for a later GC decision."
  def gc_candidates(%Community{} = community, opts \\ []) do
    GroupherServer.CMS.Assets.GC.candidates(community, opts)
  end

  @doc "Creates an immutable, reviewable global replacement plan."
  def create_replacement_plan(%Community{} = community, attrs, %User{} = user) do
    __MODULE__.ReplacementPlan.create(community, attrs, user)
  end

  @doc "Applies a replacement plan one Article command at a time."
  def apply_replacement_plan(
        %CMS.Model.AssetReplacementPlan{} = plan,
        %User{} = user,
        opts \\ []
      ) do
    __MODULE__.ReplacementPlan.apply(plan, user, opts)
  end

  @doc "Repairs missing provider-delete outbox intents for old deleted assets."
  def reconcile_provider_deletions(%Community{} = community, opts \\ []) do
    ProviderReconciliation.enqueue_missing(community, opts)
  end
end
