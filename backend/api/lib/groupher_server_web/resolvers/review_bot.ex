defmodule GroupherServerWeb.Resolvers.ReviewBot do
  @moduledoc """
  GraphQL entry points for ReviewBot policy reads and Receipt-backed updates.

  Business position:

      GraphQL ReviewBot field
        -> resolver authorizes system/community scope
          -> ReviewBot config query or update command
  """

  alias GroupherServer.CMS
  alias GroupherServer.{FrontDesk, ReviewBot}
  alias CMS.Model.Community

  @doc """
  Returns the community's review policy for the requested subject type.

  Resolves the community slug and checks read access for the current actor.
  A platform scope or an unrecognized scope returns an invalid configuration error.
  """
  def review_bot_config(_parent, %{scope: scope, subject_type: subject_type}, %{context: context}) do
    with {:ok, resolved_scope, _community_id} <- resolve_scope(scope),
         actor when not is_nil(actor) <- Map.get(context, :cur_user),
         {:ok, config} <- ReviewBot.get_community_config(resolved_scope, actor, subject_type) do
      {:ok, config}
    else
      nil -> {:error, GroupherServer.CMS.permission_denied_error()}
      {:error, _reason} = error -> error
      _ -> {:error, GroupherServer.CMS.permission_denied_error()}
    end
  end

  @doc """
  Submits a version-checked policy update on behalf of the signed-in actor.

  Maps GraphQL review settings to the command attributes and forwards the supplied
  command ID. Returns the command result or a scope or authorization error.
  """
  def update_review_bot_config(_parent, %{input: input, command_id: command_id}, %{
        context: context
      }) do
    with {:ok, scope, _community_id} <- resolve_scope(input.scope),
         actor when not is_nil(actor) <- Map.get(context, :cur_user),
         attrs <- %{
           review_mode: input.review_mode,
           ban_words: input.review_ban_words,
           prompt: input.review_prompt
         } do
      ReviewBot.update_config(
        scope,
        input.subject_type,
        input.expected_version,
        attrs,
        actor,
        command_id
      )
    else
      nil -> {:error, GroupherServer.CMS.permission_denied_error()}
      {:error, _reason} = error -> error
      _ -> {:error, GroupherServer.CMS.permission_denied_error()}
    end
  end

  defp resolve_scope(%{type: :platform}), do: {:error, ReviewBot.invalid_config_error()}

  defp resolve_scope(%{type: :community, community: slug}) when is_binary(slug) do
    with {:ok, %Community{} = community} <- FrontDesk.resolve_community(slug, mode: :internal) do
      {:ok, %{type: :community, community: community}, community.id}
    end
  end

  defp resolve_scope(_scope), do: {:error, ReviewBot.invalid_config_error()}
end
