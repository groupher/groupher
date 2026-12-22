defmodule GroupherServer.CMS.Communities do
  @moduledoc """
  Public CMS boundary for community lifecycle, membership, tags, and discovery reads.

  Business position:

      GraphQL resolver / job
        -> CMS facade
        -> Communities.Query / Persist / Commands / Lifecycle
        -> Repo / external boundary
  """

  require GroupherServer.CMS.Communities.ErrorCat

  alias __MODULE__.{
    Count,
    Creation,
    Query,
    NameAvailability,
    NameRules,
    Setup,
    SlugClaims,
    Commands,
    Workflow
  }

  alias GroupherServer.{Accounts, CMS, ErrorCat}
  alias Accounts.Model.User
  alias CMS.FrontDesk
  alias CMS.Communities.ErrorCat, as: CommunityErrorCat
  alias CMS.Communities.Lifecycle
  alias CMS.Communities.Categories.Commands.Create, as: CreateCategoryCommand
  alias CMS.Communities.Categories.Commands.Delete, as: DeleteCategoryCommand
  alias CMS.Communities.Categories.Commands.Set, as: SetCategoryCommand
  alias CMS.Communities.Categories.Commands.Unset, as: UnsetCategoryCommand
  alias CMS.Communities.Categories.Commands.Update, as: UpdateCategoryCommand
  alias CMS.Communities.Subscriptions.Commands.Subscribe, as: SubscribeCommand
  alias CMS.Communities.Subscriptions.Commands.Unsubscribe, as: UnsubscribeCommand
  alias CMS.Communities.Subscriptions.Setup, as: SubscriptionsSetup
  alias CMS.Communities.Subscribers.Query, as: SubscribersQuery
  alias CMS.Communities.Tags.Query, as: Tags
  alias CMS.Communities.Tags.Stats, as: Stats
  alias CMS.Communities.Commands.Create, as: CreateCommand
  alias CMS.Communities.Commands.Update, as: UpdateCommand

  alias CMS.Communities.Tags.Commands.{
    Create,
    CreateTagGroup,
    Delete,
    DeleteTagGroup,
    Update,
    UpdateTagGroup
  }

  alias CMS.Model.{Category, Community, CommunityTag, CommunityTagGroup}
  alias Helper.T

  @default_fetch_opts [inc_views: true]

  # Read
  @doc "Builds the canonical public Community collection scope."
  defdelegate public_query(), to: Query

  @doc "Fetches a Community through the Gate-scoped read boundary."
  @spec fetch(String.t()) :: T.domain_res(Community.t())
  def fetch(slug), do: fetch(slug, @default_fetch_opts)

  @doc "Fetches a community for an anonymous viewer using the supplied read options."
  @spec fetch(String.t(), keyword() | User.t()) :: T.domain_res(Community.t())
  def fetch(slug, opt) when is_list(opt), do: fetch_for_viewer(slug, nil, opt)
  def fetch(slug, %User{} = user), do: fetch_for_viewer(slug, user, @default_fetch_opts)

  @doc "Fetches a community and decorates it with the signed-in viewer's state."
  @spec fetch(String.t(), User.t(), keyword()) :: T.domain_res(Community.t())
  def fetch(slug, %User{} = user, opt), do: fetch_for_viewer(slug, user, opt)

  @doc "Checks for Community members outside a user set after owner-scoped admission."
  def members_outside?(community_ref, excluded_ids, %User{} = actor)
      when is_binary(community_ref) and is_list(excluded_ids) do
    if Enum.all?(excluded_ids, &(is_integer(&1) and &1 > 0)) do
      with {:ok, community} <- FrontDesk.community({:ref, community_ref}, actor, mode: :owner) do
        Query.members_outside?(community, excluded_ids)
      end
    else
      {:error, :invalid_community_member_ids}
    end
  end

  def members_outside?(_, _, _), do: {:error, :permission_denied}

  defp fetch_for_viewer(slug, actor, opts) do
    with {:ok, mode} <- read_mode(opts),
         {:ok, community} <- read_community(slug, actor, mode),
         {:ok, community} <- Workflow.maybe_increment_views(community, opts),
         {:ok, community} <- add_viewer_states(community, actor) do
      {:ok, community}
    else
      {:error, reason} -> {:error, normalize_fetch_error(reason)}
    end
  end

  defp read_mode(opts) do
    case Keyword.get(opts, :policy_mode, :public) do
      :public -> {:ok, :public}
      :admin -> {:ok, :admin}
      :owner -> {:ok, :owner}
      :admin_management -> {:ok, :admin}
      :operations -> {:ok, :internal}
      _ -> {:error, CMS.Gate.ErrorCat.unknown_policy_mode()}
    end
  end

  defp read_community(slug, _actor, :internal), do: FrontDesk.community(slug, mode: :internal)
  defp read_community(slug, actor, mode), do: FrontDesk.community(slug, actor, mode: mode)

  defp add_viewer_states(community, %User{id: user_id}) do
    meta = community.meta || %{}

    {:ok,
     Map.merge(community, %{
       viewer_has_subscribed: user_id in Map.get(meta, :subscribed_user_ids, []),
       viewer_is_admin: user_id in Map.get(meta, :admins_ids, [])
     })}
  end

  defp add_viewer_states(community, _actor), do: {:ok, community}

  defp normalize_fetch_error(%ErrorCat.Error{
         reason: :custom,
         details: %{reason: :not_exist}
       }) do
    CommunityErrorCat.not_exist("Community")
  end

  defp normalize_fetch_error(reason), do: reason

  @doc "Checks whether a community name is available in the shared namespace."
  @spec check_name(term()) :: T.domain_res(map())
  def check_name(slug), do: check_name(slug, [])

  @doc "Checks a community name using the optional normalization and availability settings."
  @spec check_name(term(), keyword()) :: T.domain_res(map())
  def check_name(slug, opts) do
    case NameAvailability.check(slug, opts) do
      {:ok, normalized_slug} ->
        {:ok, %{normalized_slug: normalized_slug, available: true, reason_code: nil}}

      {:error, reason} ->
        {:ok,
         %{
           normalized_slug: NameRules.normalize(slug),
           available: false,
           reason_code: reason_code(reason)
         }}
    end
  end

  defp reason_code(CommunityErrorCat.error_pattern(reason: reason)), do: Atom.to_string(reason)
  defp reason_code(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_code(_reason), do: "unknown"

  # List
  @doc "Pages communities with an explicit Pagi position and optional viewer."
  defdelegate paged(filter, pagi), to: Query, as: :page
  @doc "Pages communities with an explicit viewer used to resolve viewer-specific fields."
  defdelegate paged(filter, pagi, viewer), to: Query, as: :page

  # Write
  @doc "Creates a Community through the explicit command boundary."
  @spec create(map(), User.t(), Ecto.UUID.t()) :: T.domain_res(Community.t())
  def create(args, %User{} = user, command_id), do: CreateCommand.execute(args, user, command_id)

  @doc "Updates Community fields with the caller-provided command identity."
  @spec update(Community.t(), map(), User.t() | :operations, Ecto.UUID.t()) ::
          T.domain_res(Community.t())
  def update(%Community{} = community, args, actor, command_id) do
    UpdateCommand.execute_pipeline(community, args, actor, command_id)
  end

  @doc "Updates Community fields under an explicitly owned operation UUID."
  @spec update_operations(Community.t(), map(), Ecto.UUID.t()) :: T.domain_res(Community.t())
  def update_operations(%Community{} = community, args, operation_ref)
      when is_binary(operation_ref) do
    UpdateCommand.execute_workflow(community, args, :operations, operation_ref)
  end

  @doc "Updates the derived contribution digest under an explicitly owned operation UUID."
  @spec update_contribution_digest(Community.t(), [integer()], Ecto.UUID.t()) ::
          T.domain_res(Community.t())
  def update_contribution_digest(%Community{} = community, digest, operation_ref)
      when is_list(digest) and is_binary(operation_ref) do
    Workflow.update_contribution_digest(community, digest, operation_ref)
  end

  @doc "Creates a Community from an approved Application through its durable workflow owner."
  @spec create_from_application(String.t(), String.t()) :: T.domain_res(term())
  def create_from_application(application_ref, operation_ref) do
    Creation.create_from_application(application_ref, operation_ref)
  end

  @doc "Runs retryable Community setup through its durable workflow owner."
  @spec run_setup(String.t(), String.t()) :: T.domain_res(term())
  def run_setup(community_ref, operation_ref), do: Setup.run(community_ref, operation_ref)

  @doc "Runs setup retry through the Application `receipt_pipeline`."
  @spec retry_setup(String.t(), User.t(), integer(), Ecto.UUID.t()) :: T.domain_res(term())
  def retry_setup(application_ref, %User{} = reviewer, expected_version, command_id) do
    CMS.CommunityApplications.Commands.RetrySetup.execute(
      application_ref,
      reviewer,
      expected_version,
      command_id
    )
  end

  @doc "Runs `mark_setup_failed` through the public `Communities` boundary."
  @spec mark_setup_failed(String.t(), String.t(), term(), integer()) :: T.domain_res(term())
  def mark_setup_failed(application_ref, operation_ref, reason, attempt) do
    Setup.mark_failed(application_ref, operation_ref, reason, attempt)
  end

  # Lifecycle commands
  @doc "Requests reversible Community destruction through the Lifecycle boundary."
  @spec request_destroy(String.t() | integer(), keyword()) :: T.domain_res(term())
  def request_destroy(community_ref, opts \\ []) do
    Lifecycle.request_destroy(community_ref, opts)
  end

  @doc "Runs an authenticated destroy request behind the command receipt boundary."
  @spec request_destroy(Community.t(), User.t(), keyword()) :: T.domain_res(Community.t())
  def request_destroy(%Community{} = community, %User{} = actor, opts) do
    Commands.RequestDestroy.execute(community, actor, opts)
  end

  @doc "Runs `restore` through the public `Communities` boundary."
  @spec restore(String.t() | integer(), keyword()) :: T.domain_res(term())
  def restore(community_ref, opts \\ []), do: Lifecycle.restore(community_ref, opts)

  @doc "Schedules irreversible Community destruction through Lifecycle."
  @spec schedule_destroy(String.t() | integer(), keyword()) :: T.domain_res(term())
  def schedule_destroy(community_ref, opts \\ []) do
    Lifecycle.schedule_destroy(community_ref, opts)
  end

  @doc "Cancels a pending Community destruction during its grace period."
  @spec cancel_destroy(String.t() | integer(), keyword()) :: T.domain_res(term())
  def cancel_destroy(community_ref, opts \\ []) do
    Lifecycle.cancel_destroy(community_ref, opts)
  end

  @doc "Runs `destroy` through the public `Communities` boundary."
  @spec destroy(String.t() | integer(), keyword()) :: T.domain_res(term())
  def destroy(community_ref, opts \\ []), do: Lifecycle.destroy(community_ref, opts)

  @doc "Runs `release_expired_slug_claims` through the public `Communities` boundary."
  @spec release_expired_slug_claims(DateTime.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def release_expired_slug_claims(now), do: SlugClaims.release_expired(now)

  # Members
  @doc "Pages community members with an explicit Pagi position and optional viewer."
  def members(type, community, filter, pagi, viewer \\ nil)

  def members(:subscribers, %Community{} = community, filter, pagi, viewer) do
    SubscribersQuery.page(community, filter, pagi, viewer)
  end

  def members(:admins, %Community{} = community, filter, pagi, _viewer) do
    CMS.Communities.Admins.Query.page(community, filter, pagi)
  end

  def members(type, community_ref, filter, pagi, viewer)
      when type == :subscribers do
    with {:ok, community} <- FrontDesk.community(community_ref, mode: :internal) do
      members(type, community, filter, pagi, viewer)
    end
  end

  # Category

  @doc "Creates a category from its community slug, attributes, actor, and command identity."
  @spec create_category(map(), User.t(), Ecto.UUID.t()) :: T.domain_res(Category.t())
  def create_category(%{community: community} = attrs, %User{} = user, command_id) do
    CreateCategoryCommand.execute(community, attrs, user, command_id)
  end

  @doc "Returns the ordered category configuration."
  defdelegate categories(), to: Query

  @doc "Updates a category with an actor and command identity."
  @spec update_category(String.t(), map(), User.t(), Ecto.UUID.t()) :: T.domain_res(Category.t())
  def update_category(community, attrs, %User{} = user, command_id) do
    UpdateCategoryCommand.execute(community, attrs, user, command_id)
  end

  @doc "Deletes the selected category using the actor and command identity."
  @spec delete_category(String.t(), T.id(), User.t(), Ecto.UUID.t()) :: T.domain_res(Category.t())
  def delete_category(community, id, %User{} = user, command_id) do
    DeleteCategoryCommand.execute(community, id, user, command_id)
  end

  @doc "Associates a category with the community using the actor and command identity."
  @spec set_category(Community.t(), T.id(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Community.t())
  def set_category(%Community{} = community, category_id, %User{} = user, command_id) do
    SetCategoryCommand.execute(community, category_id, user, command_id)
  end

  @doc "Removes the community's category association using the actor and command identity."
  @spec unset_category(Community.t(), T.id(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Community.t())
  def unset_category(%Community{} = community, category_id, %User{} = user, command_id) do
    UnsetCategoryCommand.execute(community, category_id, user, command_id)
  end

  # Subscribe

  @doc "Runs the user subscription `receipt_pipeline`."
  @spec subscribe(Community.t() | String.t(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Community.t())
  def subscribe(community, %User{} = user, command_id) do
    SubscribeCommand.execute(community, user, command_id)
  end

  @doc "Runs the user unsubscribe `receipt_pipeline`."
  @spec unsubscribe(Community.t() | String.t(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Community.t())
  def unsubscribe(community, %User{} = user, command_id) do
    UnsubscribeCommand.execute(community, user, command_id)
  end

  @doc "Runs `subscribe_ifnot` through the public `Communities` boundary."
  @spec subscribe_ifnot(Community.t(), User.t()) :: T.domain_res(Community.t())
  def subscribe_ifnot(%Community{} = community, %User{} = user) do
    SubscriptionsSetup.subscribe_ifnot(community, user)
  end

  @doc "在互动消费者事务中集合核对已有订阅关系。"
  def subscribe_many_ifnot(subscriptions) do
    SubscriptionsSetup.subscribe_many_ifnot(subscriptions)
  end

  @doc "Runs `subscribe_default_ifnot` through the public `Communities` boundary."
  @spec subscribe_default_ifnot(User.t()) :: T.domain_res(atom() | Community.t())
  def subscribe_default_ifnot(%User{} = user) do
    SubscriptionsSetup.subscribe_default_ifnot(user)
  end

  # Count
  @doc "Updates one community count for the specified user and count operation."
  @spec update_count(Community.t(), User.t(), atom(), atom()) :: T.domain_res(Community.t())
  def update_count(%Community{} = community, %User{} = user, type, opt) do
    Count.update(community, user, type, opt)
  end

  @doc "Updates a community count either for a single community or for a list of communities."
  @spec update_count(Community.t(), atom()) :: T.domain_res(Community.t())
  def update_count(%Community{} = community, type), do: Count.update(community, type)

  @spec update_count([Community.t()], atom()) :: T.domain_res(atom())
  def update_count(communities, type) when is_list(communities) do
    Count.update(communities, type)
  end

  @doc "Runs `count` through the public `Communities` boundary."
  @spec count(Community.t(), atom()) :: T.domain_res(integer())
  def count(%Community{} = community, type), do: Count.count(community, type)

  # Tags

  @doc "Creates a community tag from a reference, thread, attributes, actor, and command identity."
  def create_tag(%Community{} = community, thread, attrs, %User{} = user, command_id) do
    Create.execute(community, thread, attrs, user, command_id)
  end

  def create_tag(community_ref, thread, attrs, %User{} = user, command_id) do
    with {:ok, community} <- FrontDesk.community(community_ref, mode: :internal) do
      Create.execute(community, thread, attrs, user, command_id)
    end
  end

  @doc "Updates a tag using the actor and command identity."
  def update_tag(id, attrs, %User{} = user, command_id) do
    Update.execute(id, attrs, user, command_id)
  end

  @doc "Creates a tag group with actor and command identity."
  def create_tag_group(%Community{} = community, thread, attrs, %User{} = user, command_id) do
    CreateTagGroup.execute(community, thread, attrs, user, command_id)
  end

  def create_tag_group(community_ref, thread, attrs, %User{} = user, command_id) do
    with {:ok, community} <- FrontDesk.community(community_ref, mode: :internal) do
      CreateTagGroup.execute(community, thread, attrs, user, command_id)
    end
  end

  @doc "Updates a tag group with actor and command identity."
  def update_tag_group(%Community{} = community, thread, id, attrs, %User{} = user, command_id) do
    UpdateTagGroup.execute(community, thread, id, attrs, user, command_id)
  end

  def update_tag_group(community_ref, thread, id, attrs, %User{} = user, command_id) do
    with {:ok, community} <- FrontDesk.community(community_ref, mode: :internal) do
      UpdateTagGroup.execute(community, thread, id, attrs, user, command_id)
    end
  end

  @doc "Deletes a tag group with actor and command identity."
  def delete_tag_group(%Community{} = community, thread, id, %User{} = user, command_id) do
    DeleteTagGroup.execute(community, thread, id, user, command_id)
  end

  def delete_tag_group(community_ref, thread, id, %User{} = user, command_id) do
    with {:ok, community} <- FrontDesk.community(community_ref, mode: :internal) do
      DeleteTagGroup.execute(community, thread, id, user, command_id)
    end
  end

  @doc "Returns a tag group's title through the Communities read boundary."
  @spec tag_group_title(T.id()) :: {:ok, String.t() | nil}
  def tag_group_title(group_id) do
    case FrontDesk.community_tag_group(group_id) do
      {:ok, group} -> {:ok, group.title}
      {:error, _reason} -> {:ok, nil}
    end
  end

  @doc "Returns tag-group titles keyed by id for GraphQL batch resolution."
  @spec tag_group_titles([T.id()]) :: map()
  def tag_group_titles(group_ids), do: Tags.group_titles(group_ids)

  @doc "Accepts batch resolver options and returns titles keyed by tag-group id."
  @spec tag_group_titles(keyword(), [T.id()]) :: map()
  def tag_group_titles(_batch_opts, group_ids), do: Tags.group_titles(group_ids)

  @doc "Deletes a tag with the signed-in actor and command identity."
  def delete_tag(id, %User{} = user, command_id), do: Delete.execute(id, user, command_id)

  @doc "Associates a tag with an Article using actor and command identity."
  def set_tag(article, id, %User{} = user, command_id) do
    CMS.Communities.Tags.Commands.Set.execute(article, id, user, command_id)
  end

  @doc "Removes a tag association using actor and command identity."
  def unset_tag(article, id, %User{} = user, command_id) do
    CMS.Communities.Tags.Commands.Unset.execute(article, id, user, command_id)
  end

  @doc "Runs `tag_groups` through the public `Communities` boundary."
  @spec tag_groups(map()) :: T.domain_res(list(CommunityTagGroup.t()))
  def tag_groups(filter), do: Tags.groups(filter)

  @doc "Reorders tags within one group using actor and command identity."
  def reindex_tags_in_group(community, thread, group, tags, %User{} = user, command_id) do
    CMS.Communities.Tags.Commands.ReindexTagsInGroup.execute(
      community,
      thread,
      group,
      tags,
      user,
      command_id
    )
  end

  @doc "Reorders tags across groups using actor and command identity."
  def reindex_tags_across_groups(community, thread, tags, %User{} = user, command_id) do
    CMS.Communities.Tags.Commands.ReindexTagsAcrossGroups.execute(
      community,
      thread,
      tags,
      user,
      command_id
    )
  end

  @doc "Reorders tag groups using actor and command identity."
  def reindex_tag_groups(community, thread, groups, %User{} = user, command_id) do
    CMS.Communities.Tags.Commands.ReindexTagGroups.execute(
      community,
      thread,
      groups,
      user,
      command_id
    )
  end

  @doc "Runs `tag_stats` through the public `Communities` boundary."
  @spec tag_stats(CommunityTag.t() | T.id()) :: T.domain_res(term())
  def tag_stats(tag), do: Stats.get(tag)

  @doc "Reads one tag's statistics by community, thread, and tag slug."
  @spec tag_stats(String.t(), atom(), String.t()) :: T.domain_res(term())
  def tag_stats(community, thread, slug), do: Stats.get(community, thread, slug)

  @doc "Runs `rebuild_tag_stats` through the public `Communities` boundary."
  @spec rebuild_tag_stats(CommunityTag.t() | T.id()) :: T.domain_res(term())
  def rebuild_tag_stats(tag), do: Stats.rebuild(tag)

  @doc "Runs `rebuild_tag_stats_for_community` through the public `Communities` boundary."
  @spec rebuild_tag_stats_for_community(Community.t() | String.t(), atom()) :: T.domain_res(:pass)
  def rebuild_tag_stats_for_community(community, thread \\ :post) do
    Stats.rebuild_for_community(community, thread)
  end

  # Count helpers (migrated from CommunityCRUD)
  @doc "Updates count field through the `Communities` write boundary."
  @spec update_count_field(Community.t() | [Community.t()], atom()) ::
          T.domain_res(Community.t() | :pass)
  def update_count_field(%Community{} = community, field) do
    Count.update(community, field)
  end

  def update_count_field(communities, thread) when is_list(communities) do
    Count.update(communities, thread)
  end

  @doc "Updates inner id through the `Communities` write boundary."
  @spec update_inner_id(Community.t(), atom(), map()) :: T.domain_res(Community.t())
  def update_inner_id(%Community{} = community, thread, attrs) do
    Count.update_inner_id(community, thread, attrs)
  end
end
