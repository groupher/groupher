defmodule GroupherServer.CMS.Wallpaper do
  @moduledoc """
  Public product facade for Wallpaper settings, upload, publish, and retention.

  One save owns one theme. Internal owner modules validate upload inputs,
  coordinate Assets Hub, commit immutable Snapshots, expose active projections,
  and clean expired lifecycle data.

  Business position:

      GraphQL mutation / query / job
        -> CMS.Wallpaper facade
        -> Query / Upload / Workflow / Retention
  """

  alias GroupherServer.{Accounts, CMS}

  alias Accounts.Model.User
  alias CMS.Model.Community
  alias CMS.Wallpaper.{Query, Retention, Upload}
  alias CMS.Wallpaper.Commands.{Publish, RestoreSnapshot}

  @doc "Returns the cross-language Wallpaper profile matrix."
  def profile_specs, do: Upload.profile_specs()

  @doc "Reports whether an Assets Hub Batch has already produced a Snapshot."
  def batch_published?(batch_ref), do: Query.batch_published?(batch_ref)

  @doc "Returns the Assets Hub targets for one theme and internal Snapshot ref."
  def required_image_targets(theme, snapshot_ref) do
    Upload.required_image_targets(theme, snapshot_ref)
  end

  @doc "Creates the temporary Assets Hub Batch for the current theme only."
  def prepare_upload(%Community{} = community, input, %User{} = user) do
    Upload.prepare(community, input, user)
  end

  @doc "Returns published images, with built-in defaults for themes not yet saved."
  def wallpaper(community_id), do: Query.wallpaper(community_id)

  @doc "Returns complete settings for the editor, using Backend defaults when absent."
  def wallpaper_settings(community_id), do: Query.wallpaper_settings(community_id)

  @doc "Returns retained history for the selected theme."
  def wallpaper_history(community_id, theme), do: Query.wallpaper_history(community_id, theme)

  @doc "Returns authorized editable Wallpaper settings for the selected community."
  def editor_settings(community_id, actor) do
    with {:ok, _community} <- editor_access(community_id, actor) do
      {:ok, Query.wallpaper_settings(community_id)}
    end
  end

  @doc "Returns retained Wallpaper history only to a configuration editor."
  def editor_history(community_id, theme, actor) do
    with {:ok, _community} <- editor_access(community_id, actor) do
      {:ok, Query.wallpaper_history(community_id, theme)}
    end
  end

  defp editor_access(community_id, %User{} = actor) do
    case CMS.Gate.access_check(actor, :dashboard_update, %Community{id: community_id}) do
      {:ok, community} ->
        {:ok, community}

      {:error, %CMS.Gate.Decision{} = decision} ->
        {:error,
         CMS.Gate.Decision.primary_error(decision) || CMS.Gate.ErrorCat.permission_denied()}
    end
  end

  defp editor_access(_community_id, _actor), do: {:error, CMS.Gate.ErrorCat.permission_denied()}

  @doc "Publishes one current-theme Snapshot, or a canonical NONE Snapshot."
  def publish(%Community{} = community, input, %User{} = user) do
    Publish.execute(community, input, user)
  end

  @doc "Restores one retained public Snapshot ID for its original theme."
  def restore_snapshot(%Community{} = community, input, %User{} = user) do
    RestoreSnapshot.execute(community, input, user)
  end

  @doc "Deletes expired receipts, Snapshots, and unreferenced generated assets."
  @spec reconcile_lifecycle() :: {:ok, map()} | {:error, term()}
  def reconcile_lifecycle, do: Retention.reconcile_lifecycle()
end
