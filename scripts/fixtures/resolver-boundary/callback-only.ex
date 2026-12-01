defmodule ResolverBoundary.CallbackOnly do
  alias GroupherServer.CMS.Communities, as: Internal

  def group(id) do
    batch({Internal, :tag_group_titles}, id, &Map.get(&1, id))
  end
end
