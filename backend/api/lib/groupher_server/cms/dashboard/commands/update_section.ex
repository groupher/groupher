defmodule GroupherServer.CMS.Dashboard.Commands.UpdateSection do
  @moduledoc """
  Updates one dashboard section inside the command receipt identity.

      Dashboard facade
        -> UpdateSection.execute
        -> Receipt claim / recovery
        -> CMS.Gate community transaction
        -> Community identity + Dashboard.Persist
        -> presentation Outbox intent
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.CMS
  alias CMS.Command.IntentCodec
  alias CMS.Dashboard.{BaseInfo, Effects, PagiMode, Presenter, SectionPayload, Persist}
  alias CMS.Dashboard.Commands.UpdateSectionConfirmation
  alias CMS.Model.{Community, CommunityDashboard}
  alias Helper.T

  @doc """
  Updates one dashboard section as an authenticated domain command.

  ## Examples

      execute(...)
      #=> {:ok, value}
  """
  @spec execute(Community.t(), atom(), map() | list() | boolean(), term(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def execute(%Community{} = community, key, args, actor, command_id) do
    run_update(community, key, command_params(key, args), actor, command_id)
  end

  @pipeline operation: :dashboard_update_section,
            confirmation: UpdateSectionConfirmation,
            target: :community,
            params: :params
  receipt_pipeline run_update(community, key, params, actor, command_id) do
    gate(fn candidate -> check_update(actor, key, candidate) end)

    change(fn canonical, operation_ref ->
      write_section(canonical, key, params, operation_ref)
    end)

    confirm(fn updated -> confirmation(key, params.value, updated) end)

    present(fn _confirmation -> Presenter.dashboard(actor, community) end)
  end

  @doc "Updates one dashboard section for a trusted operations caller."
  def execute_for_operations(%Community{} = community, key, args, operation_ref) do
    run_operations_update(community, key, command_params(key, args), operation_ref)
  end

  @pipeline operation: :dashboard_update_section_for_operations,
            access: :internal,
            operation_ref: :operation_ref,
            target: :community
  direct_pipeline run_operations_update(community, key, params, operation_ref) do
    gate(fn candidate -> check_update(:operations, key, candidate) end)

    change(fn canonical, operation_ref ->
      write_section(canonical, key, params, operation_ref)
    end)
  end

  defp check_update(actor, key, community) do
    action = if key == :rss, do: :dashboard_rss_update, else: :dashboard_update
    CMS.Gate.check_in_transaction(actor, action, community)
  end

  defp write_section(community, key, params, operation_ref) do
    write = fn ->
      with {:ok, dashboard} <- dashboard_for_update(community, key),
           {:ok, community} <- maybe_update_identity(community, key, params.value),
           {:ok, updated} <- update_dashboard(dashboard, key, params.value),
           {:ok, _event} <- enqueue_effect(community, key, operation_ref),
           {:ok, _} <-
             CMS.SearchArtiments.SourceJoint.module_change(
               key,
               community,
               dashboard,
               updated,
               operation_ref
             ) do
        {:ok, updated}
      end
    end

    cond do
      key == :enable and GroupherServer.Subs.enabled?() ->
        GroupherServer.Subs.update_post_module_in_transaction(community.ref, operation_ref, fn ->
          with {:ok, updated} <-
                 CMS.DocTree.Publication.Presentation.write_community(
                   community,
                   operation_ref,
                   write
                 ) do
            enabled = CMS.Communities.Enable.thread?(%{dashboard: updated}, :post) == {:ok, :post}
            {:ok, updated, enabled}
          end
        end)

      key in [:doc_faq, :layout, :enable] ->
        CMS.DocTree.Publication.Presentation.write_community(community, operation_ref, write)

      true ->
        write.()
    end
  end

  defp command_params(:content_shadow, enabled) when is_boolean(enabled) do
    %{section: :content_shadow, value: enabled}
  end

  defp command_params(:pagi_mode, args) when is_map(args) do
    %{section: :pagi_mode, value: Map.take(args, [:mode, :mobile_mode, :expected_revision])}
  end

  defp command_params(key, args) when is_map(args) do
    args = Map.delete(args, :command_id)

    value =
      if Map.has_key?(args, :dsb_section) or Map.has_key?(args, :community) or
           Map.has_key?(args, key) do
        SectionPayload.section_args(key, args)
      else
        args
      end

    %{section: key, value: value}
  end

  defp command_params(key, args), do: %{section: key, value: args}

  defp dashboard_for_update(community, :enable) do
    case Persist.dashboard(community) do
      {:ok, dashboard} -> {:ok, dashboard}
      {:error, _reason} -> {:error, CMS.ErrorCat.dashboard_not_found()}
    end
  end

  defp dashboard_for_update(community, _key), do: Persist.ensure_dashboard(community)

  defp maybe_update_identity(community, :base_info, value) do
    CMS.Communities.Persist.update_identity_fields(community, value)
  end

  defp maybe_update_identity(community, _key, _value), do: {:ok, community}

  defp update_dashboard(dashboard, :base_info, value) do
    value = Map.merge(value, BaseInfo.take_community_fields(value))
    Persist.replace_section(dashboard, :base_info, value)
  end

  defp update_dashboard(dashboard, :content_shadow, enabled) do
    Persist.update_content_shadow(dashboard, enabled)
  end

  defp update_dashboard(dashboard, :pagi_mode, %{
         mode: mode,
         mobile_mode: mobile_mode,
         expected_revision: revision
       }) do
    Persist.update_pagi_mode(dashboard, mode, mobile_mode, revision)
  end

  defp update_dashboard(_dashboard, :pagi_mode, _value) do
    {:error, GroupherServer.Pagi.invalid_config_context()}
  end

  defp update_dashboard(dashboard, key, value), do: Persist.replace_section(dashboard, key, value)

  defp enqueue_effect(community, :pagi_mode, operation_ref) do
    with {:ok, _} <- PagiMode.invalidate(community.slug) do
      Effects.enqueue_pagi_mode_changed(community, operation_ref)
    end
  end

  defp enqueue_effect(community, _key, operation_ref) do
    Effects.enqueue_presentation_changed(community, operation_ref)
  end

  defp confirmation(:pagi_mode, value, updated) do
    with {:ok, digest} <- IntentCodec.digest_value(value) do
      data = %{
        "section" => "pagi_mode",
        "value" => nil,
        "value_digest" => digest,
        "pagi_mode" => to_string(updated.pagi_mode),
        "pagi_mobile_mode" => to_string(updated.pagi_mobile_mode),
        "pagi_revision" => updated.pagi_revision
      }

      {:ok, %UpdateSectionConfirmation{data: data}}
    end
  end

  defp confirmation(key, value, _updated) do
    with {:ok, digest} <- IntentCodec.digest_value(value) do
      data = %{
        "section" => Atom.to_string(key),
        "value" => scalar_value(value),
        "value_digest" => digest,
        "pagi_mode" => nil,
        "pagi_mobile_mode" => nil,
        "pagi_revision" => nil
      }

      {:ok, %UpdateSectionConfirmation{data: data}}
    end
  end

  defp scalar_value(value) when is_boolean(value), do: value
  defp scalar_value(value) when is_number(value), do: value
  defp scalar_value(value) when is_binary(value), do: value
  defp scalar_value(_value), do: nil
end
