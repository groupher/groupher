defmodule ResolverBoundary.Forms do
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.Community
  alias CMS.Dashboard.ThemePreset, as: Internal

  @spec fields(Community.t()) :: term()
  def fields(%Community{id: id}) do
    _ignored = "Repo.get(Community, id)"
    # Repo.get(Community, id)
    _root_capture = &CMS.get_community/1
    _lookup = &Repo.get/2
    _preset = :default |> Internal.resolve(nil)
    _default = apply(Internal, :options, [])
    _provider = Internal.options nil
    _partial = %Community{id: id}
    Repo.get(Community, id)
  end

  def legal do
    alias SafeProtocol, as: Internal
    Internal.options()
  end

  def dynamic_callback(target), do: batch(target, 1, & &1)
end
