defmodule GroupherServer.Activity.Community do
  @moduledoc """
  Owns Community lifecycle Activity actions and projections.

      Community command -> Community Activity contract -> CommunityLog
  """

  alias GroupherServer.{Activity, CMS}
  alias Activity.Event
  alias Activity.Model.CommunityLog
  alias CMS.Model.Community

  @contracts %{
    docs_approval_policy_changed: Event.contract([:before, :after], [], [:community_log]),
    blocker_created: Event.contract([], [:type, :ref, :reason], [:community_log]),
    blocker_released: Event.contract([], [:type, :ref, :reason], [:community_log]),
    blocker_terminated: Event.contract([], [:type, :ref, :reason], [:community_log]),
    setup_failed: Event.contract([], [:stage, :reason_code, :state], [:community_log]),
    setup_retried: Event.contract([], [:stage, :state], [:community_log]),
    activated: Event.contract([], [:state], [:community_log]),
    destroy_scheduled: Event.contract([], [:state, :scheduled_at], [:community_log]),
    destroy_cancelled: Event.contract([], [:state], [:community_log]),
    destroyed: Event.contract([], [:state], [:community_log]),
    lifecycle_reconciled: Event.contract([], [:state, :reason], [:community_log]),
    admin_request_created:
      Event.contract(
        [],
        [
          :subject_user_id,
          :request_id,
          :member_id,
          :request_type,
          :proposed_permissions,
          :before_permissions,
          :after_permissions
        ],
        [:community_log]
      ),
    admin_request_decided:
      Event.contract(
        [],
        [
          :subject_user_id,
          :request_id,
          :member_id,
          :request_type,
          :decision,
          :proposed_permissions,
          :approved_permissions,
          :before_permissions,
          :after_permissions
        ],
        [:community_log]
      ),
    admin_joined:
      Event.contract(
        [],
        [
          :subject_user_id,
          :request_id,
          :member_id,
          :before_permissions,
          :after_permissions
        ],
        [:community_log]
      ),
    admin_removed:
      Event.contract(
        [],
        [:subject_user_id, :member_id, :before_permissions, :after_permissions],
        [:community_log]
      ),
    admin_permissions_changed:
      Event.contract(
        [],
        [
          :subject_user_id,
          :request_id,
          :member_id,
          :before_permissions,
          :after_permissions
        ],
        [:community_log]
      ),
    admin_request_cancelled:
      Event.contract(
        [],
        [
          :subject_user_id,
          :request_id,
          :member_id,
          :request_type,
          :proposed_permissions,
          :before_permissions,
          :after_permissions
        ],
        [:community_log]
      ),
    admin_request_expired:
      Event.contract(
        [],
        [
          :subject_user_id,
          :request_id,
          :member_id,
          :request_type,
          :proposed_permissions,
          :before_permissions,
          :after_permissions
        ],
        [:community_log]
      ),
    activity_exported:
      Event.contract(
        [:format, :query_context, :exported_count, :manifest],
        [],
        [:community_log]
      )
  }

  @doc """
  Returns Community's classified lifecycle Activity contracts.

  ## Examples

      Activity.Community.contracts()[:activated].classification
  """
  def contracts, do: Event.classify_contracts(@contracts)

  @doc """
  Returns the Community Activity log schema.

  ## Examples

      Activity.Community.schema()
  """
  def schema, do: CommunityLog

  @doc """
  Returns the field used as the Community Activity stream reference.

  ## Examples

      Activity.Community.stream_field()
  """
  def stream_field, do: :community_ref

  @doc """
  Returns the public resource type used by Community Activity filters.

  ## Examples

      Activity.Community.resource_type()
  """
  def resource_type, do: :community

  @doc """
  Builds and persists a Community Activity event.

  ## Examples

      Activity.Community.log(community, :activated, actor: actor)
  """
  def log(resource, action, opts), do: Event.log(__MODULE__, resource, action, opts)

  @doc """
  Projects a Community Activity row for a public surface.

  ## Examples

      Activity.Community.project(log, :community_log)
  """
  def project(log, surface), do: Event.project(__MODULE__, normalize_legacy_kind(log), surface)

  @doc """
  Lists the Community actions exposed on a public Activity surface.

  ## Examples

      Activity.Community.surface_actions(:community_log)
  """
  def surface_actions(surface), do: Event.surface_actions(__MODULE__, surface)

  @doc """
  Describes a Community resource for an Activity event envelope.

  ## Examples

      Activity.Community.describe(community, :activated, [])
  """
  def describe(%Community{} = community, _action, _opts) do
    {:ok, descriptor(community.id, community.slug, Event.snapshot(community, [:slug, :title]))}
  end

  def describe(%{activity_type: :community, community_id: id} = resource, _action, _opts) do
    ref = Map.get(resource, :ref, id)
    {:ok, descriptor(id, ref, Event.snapshot(resource, [:slug, :title]))}
  end

  def describe(_, _, _), do: {:error, Event.error("invalid Activity Community resource")}

  defp descriptor(id, ref, snapshot) do
    %{
      community_id: id,
      community_ref: Event.stringify(ref),
      stream_snapshot: snapshot,
      subject_type: "community",
      subject_ref: Event.stringify(ref),
      subject_snapshot: snapshot,
      target_type: nil,
      target_ref: nil,
      target_snapshot: %{}
    }
  end

  defp normalize_legacy_kind(%{action: action, metadata: metadata} = log)
       when action in [:blocker_created, :blocker_released, :blocker_terminated] and
              is_map(metadata) do
    case metadata do
      %{kind: kind} ->
        %{log | metadata: metadata |> Map.delete(:kind) |> Map.put(:type, kind)}

      %{"kind" => kind} ->
        %{log | metadata: metadata |> Map.delete("kind") |> Map.put("type", kind)}

      _ ->
        log
    end
  end

  defp normalize_legacy_kind(log), do: log
end
