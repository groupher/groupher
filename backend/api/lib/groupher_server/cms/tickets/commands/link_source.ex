defmodule GroupherServer.CMS.Tickets.Commands.LinkSource do
  @moduledoc """
  Owns the link_source Ticket command and its receipt transaction.

      Tickets facade -> LinkSource.execute -> Gate -> Lifecycle/Persist -> Activity/Outbox
  """
  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter
  alias GroupherServer.CMS
  alias CMS.Tickets.Commands.MutationConfirmation, as: Confirmation

  @doc "Executes the link_source command through the canonical receipt boundary."
  def execute(community, ticket_id, type, id, expected_version, actor, command_id) do
    with {:ok, {type, source_id}} <- parse_target(type, id) do
      command_params =
        %{
          "type" => "link_source",
          "ticket_id" => ticket_id,
          "source_type" => to_string(type),
          "expected_version" => expected_version
        }
        |> put_source_intent(type, id, source_id)

      run(
        community,
        ticket_id,
        type,
        source_id,
        expected_version,
        actor,
        command_id,
        command_params
      )
    end
  end

  defp put_source_intent(params, :post, %{source_id: id, source_path: nil}, source) do
    put_source_intent(params, :post, id, source)
  end

  defp put_source_intent(params, :post, id, _source) when is_binary(id) do
    Map.put(params, "post_id", id)
  end

  defp put_source_intent(params, _type, _input, source), do: Map.put(params, "source_id", source)

  defp parse_target(type, %{source_id: id, source_path: nil}) when is_binary(id) do
    CMS.Tickets.Model.Source.parse_target(type, id)
  end

  defp parse_target(type, %{source_id: nil, source_path: path}) when is_map(path) do
    parse_target(type, path)
  end

  defp parse_target(type, %{parent_thread: thread, parent_number: number} = path)
       when thread in [:post, :blog, :changelog, :doc, :ticket] and is_integer(number) and
              number > 0 do
    comment = path[:comment_number]
    expected = if is_nil(comment), do: thread, else: :comment

    if type in [expected, to_string(expected), String.upcase(to_string(expected))] and
         (is_nil(comment) or (is_integer(comment) and comment > 0)) do
      {:ok, {expected, %{parent_thread: thread, parent_number: number, comment_number: comment}}}
    else
      {:error, CMS.Tickets.ErrorCat.invalid_ticket_content()}
    end
  end

  defp parse_target(_type, path) when is_map(path) do
    {:error, CMS.Tickets.ErrorCat.invalid_ticket_content()}
  end

  defp parse_target(type, id), do: CMS.Tickets.Model.Source.parse_target(type, id)

  defp resolve_target(community, path) when is_map(path) do
    CMS.Tickets.SourceTarget.resolve(community, path)
  end

  defp resolve_target(_community, id), do: {:ok, id}

  @pipeline operation: :ticket_link_source,
            confirmation: Confirmation,
            target: :community,
            params: [:command_params]
  receipt_pipeline run(
                     community,
                     ticket_id,
                     type,
                     source_id,
                     expected_version,
                     actor,
                     command_id,
                     command_params
                   ) do
    gate(fn candidate ->
      CMS.Gate.check_community_workflow_in_transaction(actor, :ticket_link_source, candidate)
    end)

    change(fn canonical, operation_ref ->
      with {:ok, id} <- resolve_target(canonical, source_id) do
        CMS.Tickets.Persist.link_source(canonical, ticket_id, type, id, expected_version, %{
          actor: actor,
          command_id: command_id,
          operation_ref: operation_ref
        })
      end
    end)

    confirm(fn ticket_id ->
      {:ok,
       %Confirmation{
         data: %{
           "ticket_id" => ticket_id,
           "community_id" => community.id,
           "action" => "ticket_link_source"
         }
       }}
    end)

    present(fn %Confirmation{data: %{"ticket_id" => ticket_id}} ->
      CMS.Tickets.Query.get_internal(community, ticket_id, actor)
    end)
  end
end
