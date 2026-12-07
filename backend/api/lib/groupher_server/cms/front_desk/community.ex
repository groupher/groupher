defmodule GroupherServer.CMS.FrontDesk.Community do
  @moduledoc """
  Reads Communities and Community Tags for the CMS FrontDesk facade.

  The facade accepts public, actor-aware admin, and trusted internal
  reads. Internal mode uses the existing Gate operations lifecycle policy
  behind the stable `:internal` API; callers do not pass an operations actor.

  Business position:

      CMS.FrontDesk facade
        -> FrontDesk.Community
        -> Gate Scope / Repo
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.Gate
  alias CMS.Communities.ErrorCat, as: CommunityErrorCat

  alias CMS.Gate.Context.Scope.Community, as: CommunityContext
  alias CMS.Gate.ErrorCat, as: GateErrorCat
  alias CMS.Model.{Community, CommunityTag}
  alias Helper.{ORM, T}

  @doc "Reads one Community by id, public slug, or explicitly tagged stable ref."
  @spec read(integer() | String.t() | {:ref, String.t()}) ::
          {:ok, Community.t()} | {:error, map()}
  def read(ref), do: read(ref, nil, [])

  @doc "Reads one Community with an explicit actor-aware policy mode."
  @spec read(integer() | String.t() | {:ref, String.t()}, term(), keyword()) ::
          {:ok, Community.t()} | {:error, map()}
  def read(ref, actor, opts) when is_list(opts) do
    mode = Keyword.get(opts, :mode, :public)
    view = Keyword.get(opts, :view, :default)
    {policy_mode, actor} = effective_policy(mode, actor)

    with {:ok, preloads} <- view_preloads(view),
         {:ok, context} <- scope_context(policy_mode),
         %Ecto.Query{} = query <- Gate.scope(Community, actor, :read, context),
         %Ecto.Query{} = query <- where_ref(query, ref),
         query <- preload_view(query, preloads),
         {:ok, community} <- query |> Repo.one() |> done() do
      ORM.fill_meta(community)
    end
  end

  defp where_ref(query, id) when is_integer(id) do
    where(query, [community], community.id == ^id)
  end

  defp where_ref(query, {:ref, ref}) when is_binary(ref) and byte_size(ref) > 0 do
    where(query, [community], community.ref == ^ref)
  end

  defp where_ref(query, slug) when is_binary(slug) do
    where(query, [community], community.slug == ^slug or community.aka == ^slug)
  end

  defp where_ref(_query, _ref), do: {:error, CommunityErrorCat.not_exist()}

  defp scope_context(policy_mode) do
    if policy_mode in CMS.Communities.Lifecycle.read_policy_modes() do
      {:ok, CommunityContext.new(policy_mode)}
    else
      {:error, GateErrorCat.unknown_policy_mode()}
    end
  end

  defp effective_policy(:internal, _actor), do: {:operations, :operations}
  defp effective_policy(mode, actor), do: {mode, actor}

  defp view_preloads(:default), do: {:ok, [:dashboard, :lifecycle]}
  defp view_preloads(:dashboard), do: {:ok, [:dashboard]}
  defp view_preloads(_view), do: {:error, CommunityErrorCat.not_exist("unsupported read view")}

  defp preload_view(query, [:dashboard]) do
    from(community in query,
      left_join: dashboard in assoc(community, :dashboard),
      preload: [dashboard: dashboard]
    )
  end

  defp preload_view(query, preloads), do: preload(query, ^preloads)

  @doc "Reads one Community Tag by database id."
  @spec tag(T.id()) :: T.domain_res(CommunityTag.t())
  def tag(id), do: ORM.find(CommunityTag, id)

  @doc "Reads one Community Tag Group by database id."
  @spec tag_group(T.id()) :: T.domain_res(CMS.Model.CommunityTagGroup.t())
  def tag_group(id), do: ORM.find(CMS.Model.CommunityTagGroup, id)

  @doc "Reads one Community Tag by public Community/thread/slug coordinates."
  @spec tag(String.t(), atom(), String.t()) :: T.domain_res(CommunityTag.t())
  def tag(community, thread, slug) do
    with {:ok, community} <- read(community) do
      ORM.find_by(CommunityTag, community_id: community.id, thread: thread, slug: slug)
    end
  end

  @doc "Reads Community Tags in the caller's requested id order."
  @spec tags([T.id()]) :: T.domain_res([CommunityTag.t()])
  def tags(tag_ids) when is_list(tag_ids) do
    positions =
      tag_ids
      |> Enum.with_index()
      |> Map.new(fn {id, index} -> {to_string(id), index} end)

    CommunityTag
    |> where([tag], tag.id in ^tag_ids)
    |> Repo.all()
    |> Enum.sort_by(&Map.get(positions, to_string(&1.id), 9_999_999))
    |> done()
  end

  defp done(nil), do: {:error, CommunityErrorCat.not_exist("Community")}
  defp done(result), do: {:ok, result}
end
