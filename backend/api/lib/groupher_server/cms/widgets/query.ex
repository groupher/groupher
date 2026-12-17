defmodule GroupherServer.CMS.Widgets.Query do
  @moduledoc """
  Resolves only enabled installations with an exact registered browser origin.

      External origin and public ID -> public community scope -> enabled installation
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.CommunityWidget
  alias CMS.Widgets.Policy

  def resolve(public_id, origin) when is_binary(origin) do
    with true <- Policy.valid_public_id?(public_id),
         %Ecto.Query{} = public <- CMS.Communities.Query.public_query() do
      readable_ids = select(public, [community], community.id)

      query =
        from(w in CommunityWidget,
          join: c in assoc(w, :community),
          where: w.public_id == ^public_id and w.enabled and ^origin in w.allowed_origins,
          where: w.community_id in subquery(readable_ids),
          preload: [community: c]
        )

      case Repo.one(query) do
        nil -> {:error, :widget_unavailable}
        installation -> {:ok, installation}
      end
    else
      _ -> {:error, :widget_unavailable}
    end
  end

  def resolve(_public_id, _origin), do: {:error, :widget_unavailable}
end
