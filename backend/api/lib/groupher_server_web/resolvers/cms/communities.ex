defmodule GroupherServerWeb.Resolvers.CMS.Communities do
  @moduledoc """
  Adapts Community, category, and tag GraphQL fields to their CMS facades.

      GraphQL Community field -> this resolver -> CMS.Communities facade
  """

  import ShortMaps
  import Absinthe.Resolution.Helpers, only: [batch: 3]

  alias GroupherServer.Pagi
  alias GroupherServer.{CMS, Subs}
  alias CMS.Model.Community

  @doc "Fetches a community by slug for the optional viewer, honoring the requested view-count flag."
  def community(_root, %{slug: slug, inc_views: inc_views}, info) do
    case GroupherServerWeb.GraphQL.PublicAdmission.viewer(info) do
      nil -> CMS.fetch_community(slug, inc_views: inc_views)
      user -> CMS.fetch_community(slug, user, inc_views: inc_views)
    end
  end

  def enabled_threads(community, _, _) do
    {:ok,
     Enum.filter(
       [:post, :blog, :changelog, :doc],
       &match?({:ok, _}, CMS.community_thread_enabled?(community, &1))
     )}
  end

  @doc "Pages communities using the supplied filter and optional viewer."
  def paged_communities(_root, args, %{context: context}) do
    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      CMS.page_communities(Map.get(args, :filter) || %{}, pagi, Map.get(context, :cur_user))
    end
  end

  @doc "Creates a community for the signed-in actor, passing command identity separately from attributes."
  def create_community(_root, args, %{context: %{cur_user: user}}) do
    CMS.create_community(Map.delete(args, :command_id), user, args[:command_id])
  end

  @doc "Updates the resolved community with the supplied attributes and command identity."
  def update_community(
        _root,
        %{community: community} = args,
        %{context: %{cur_user: user}}
      ) do
    params = Map.drop(args, [:community, :command_id])
    CMS.update_community(community, params, user, args[:command_id])
  end

  @doc "Submits the actor's request to destroy the community rather than deleting it directly."
  def request_destroy_community(_root, %{community: %Community{} = community} = args, %{
        context: %{cur_user: user}
      }) do
    CMS.request_community_destruction(community, user, command_id: args[:command_id])
  end

  @doc "Checks whether the requested community slug is available."
  def check_community_name(_root, %{slug: slug}, _info) do
    CMS.check_community_slug_availability(slug)
  end

  @doc "Lists the community categories in the CMS catalog."
  def categories(_root, _args, _info), do: CMS.list_community_categories()

  @doc "Creates a category with a title and slug in the supplied community context."
  def create_category(_root, ~m(community title slug command_id)a, %{context: %{cur_user: user}}) do
    CMS.create_community_category(
      %{community: community, title: title, slug: slug},
      user,
      command_id
    )
  end

  @doc "Deletes the identified category in the supplied community context."
  def delete_category(_root, %{community: community, id: id, command_id: command_id}, %{
        context: %{cur_user: user}
      }) do
    CMS.delete_community_category(community, id, user, command_id)
  end

  @doc "Updates a category's title by ID in the supplied community context."
  def update_category(_root, ~m(community id title command_id)a, %{context: %{cur_user: user}}) do
    CMS.update_community_category(community, %{id: id, title: title}, user, command_id)
  end

  @doc "Assigns an existing category to the community identified by the input."
  def set_category(_root, ~m(community category_id command_id)a, %{context: %{cur_user: user}}) do
    with {:ok, community} <- resolve_community(community) do
      CMS.assign_community_category(community, category_id, user, command_id)
    end
  end

  @doc "Removes the category assignment without deleting the category."
  def unset_category(_root, ~m(community category_id command_id)a, %{context: %{cur_user: user}}) do
    with {:ok, community} <- resolve_community(community) do
      CMS.unassign_community_category(community, category_id, user, command_id)
    end
  end

  defp resolve_community(%Community{} = community), do: {:ok, community}
  defp resolve_community(ref), do: GroupherServer.CMS.resolve_community_ref(ref, mode: :internal)

  def create_community_tag(
        _root,
        %{thread: thread, community: community, command_id: command_id} = args,
        %{
          context: %{cur_user: user}
        }
      ) do
    CMS.create_community_tag(community, thread, args, user, command_id)
  end

  @doc "Creates a tag group for the specified community and thread."
  def create_community_tag_group(
        _root,
        %{thread: thread, community: community, command_id: command_id} = args,
        %{context: %{cur_user: user}}
      ) do
    CMS.create_community_tag_group(community, thread, args, user, command_id)
  end

  @doc "Updates the tag identified by ID using the submitted attributes."
  def update_community_tag(_root, %{id: id, command_id: command_id} = args, %{
        context: %{cur_user: user}
      }) do
    CMS.update_community_tag(id, args, user, command_id)
  end

  @doc "Updates a tag group by ID within its community and thread."
  def update_community_tag_group(
        _root,
        %{id: id, thread: thread, community: community, command_id: command_id} = args,
        %{context: %{cur_user: user}}
      ) do
    CMS.update_community_tag_group(community, thread, id, args, user, command_id)
  end

  @doc "Deletes the specified tag group within its community and thread."
  def delete_community_tag_group(
        _root,
        %{id: id, thread: thread, community: community, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.delete_community_tag_group(community, thread, id, user, command_id)
  end

  @doc "Deletes the community tag identified by ID."
  def delete_community_tag(_root, %{id: id, command_id: command_id}, %{context: %{cur_user: user}}) do
    CMS.delete_community_tag(id, user, command_id)
  end

  @doc "Assigns the specified community tag to the resolved article."
  def set_community_tag(_root, ~m(article community_tag_id command_id)a, %{
        context: %{cur_user: user}
      }) do
    CMS.tag_article(article, community_tag_id, user, command_id)
  end

  @doc "Removes the specified tag from the article without deleting the tag."
  def unset_community_tag(_root, ~m(article community_tag_id command_id)a, %{
        context: %{cur_user: user}
      }) do
    CMS.untag_article(article, community_tag_id, user, command_id)
  end

  @doc "Lists tag groups for the requested community and thread."
  def community_tag_groups(_root, ~m(community thread)a, info) do
    alias GroupherServerWeb.GraphQL.{PublicAdmission, PublicResult}

    if PublicAdmission.public_read?(info) do
      with {:ok, resource} <- CMS.resolve_community_ref(community) do
        CMS.list_community_tag_groups(%{community_id: resource.id, thread: thread})
        |> PublicResult.bounded_groups(info.context)
      end
    else
      CMS.list_community_tag_groups(~m(community thread)a)
    end
  end

  @doc "Reads tag statistics from the parent tag or by community, thread, and slug."
  def community_tag_stats(_root, ~m(community thread slug)a, _info) do
    CMS.community_tag_stats(community, thread, slug)
  end

  def community_tag_stats(root, _args, _info) do
    CMS.community_tag_stats(root)
  end

  @doc "Returns the supplied group title or name, batching lookups when only a group ID is available."
  def community_tag_group_title(%{tag_group: %{title: title}}, _args, _info) do
    {:ok, title}
  end

  def community_tag_group_title(%{group: group}, _args, _info) when is_binary(group) do
    {:ok, group}
  end

  def community_tag_group_title(%{group_id: group_id}, _args, _info) when not is_nil(group_id) do
    batch({CMS, :list_community_tag_group_titles}, group_id, fn titles ->
      {:ok, Map.get(titles, group_id)}
    end)
  end

  def community_tag_group_title(_, _args, _info) do
    {:ok, nil}
  end

  @doc "Reorders tags within one group and returns a done flag on success."
  def reindex_community_tags(_root, ~m(community thread group_id tags command_id)a, %{
        context: %{cur_user: user}
      }) do
    with {:ok, _} <-
           CMS.reindex_tags_in_group(
             community,
             thread,
             group_id,
             tags,
             user,
             command_id
           ) do
      {:ok, %{done: true}}
    end
  end

  @doc "Reindexes tags across groups in the community thread and returns a done flag on success."
  def reindex_community_tags_across_groups(_root, ~m(community thread tags command_id)a, %{
        context: %{cur_user: user}
      }) do
    with {:ok, _} <-
           CMS.reindex_tags_across_groups(community, thread, tags, user, command_id) do
      {:ok, %{done: true}}
    end
  end

  @doc "Reorders the community thread's tag groups and returns a done flag on success."
  def reindex_community_tag_groups(_root, ~m(community thread groups command_id)a, %{
        context: %{cur_user: user}
      }) do
    with {:ok, _} <-
           CMS.reindex_community_tag_groups(community, thread, groups, user, command_id) do
      {:ok, %{done: true}}
    end
  end

  @doc "仅由社区所有者按原成员实例和授权边界变更。"
  def update_private_membership(_, args, %{context: %{cur_user: actor}}) do
    with true <- Subs.publication_live?(),
         {user_id, ""} when user_id in 0..9_223_372_036_854_775_807 <- Integer.parse(args.user_id),
         {member_id, ""} when member_id in 0..9_223_372_036_854_775_807 <-
           Integer.parse(args.member_id),
         params = %{
           user_id: user_id,
           member_id: member_id,
           action: args.action,
           boundary: args.boundary
         },
         {:ok, result} <-
           CMS.update_private_membership(args.community, actor, args.command_id, params) do
      {:ok,
       %{
         member_id: result.receipt["member_id"],
         boundary: result.receipt["boundary"],
         current_boundary: result.boundary
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_private_membership}
    end
  end

  @doc "仅返回本人当前社区选择，缺少有效规则域时不提供入口。"
  def community_subscription_choice(_root, %{community: community}, %{context: %{cur_user: actor}}) do
    case Subs.community_choice(community, actor) do
      {:ok, %{current: current} = choice} -> {:ok, %{choice | current: present_choice(current)}}
      result -> result
    end
  end

  @doc "按本人和可读社区分页，忽略外部用户身份。"
  def paged_own_community_subscriptions(_root, args, %{context: %{cur_user: actor}}) do
    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      Subs.page_own_communities(actor, pagi)
    end
  end

  @doc "请求只接受动作、原关系及修订。重放保留回执并重新核验当前选择。"
  def update_community_subscription(_root, args, %{context: %{cur_user: actor}}) do
    with {id, ""} when id in 0..9_223_372_036_854_775_807 <- Integer.parse(args.subscription_id),
         request = %{action: args.action, subscription_id: id, revision: args.revision},
         {:ok, result} <- Subs.update_community(args.community, actor, args.command_id, request) do
      receipt = %{
        subscription_id: result.receipt["subscription_id"],
        revision: result.receipt["revision"]
      }

      {:ok, %{receipt: receipt, current: present_choice(result.current)}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_subscription_request}
    end
  end

  @doc "按本人可读的已发布用户 Ticket 路径读取进展订阅。"
  def ticket_subscription_choice(root, args, info) do
    with {:ok, params} <- ticket_subscription_params(args, info.context.cur_user),
         {:ok, choice} <- post_subscription_choice(root, params, info) do
      {:ok, choice}
    else
      {:error, reason} -> CMS.ticket_subscription_error(reason)
    end
  end

  @doc "按原绑定更新本人 Ticket 进展订阅。"
  def update_ticket_subscription(root, args, info) do
    with {:ok, params} <- ticket_subscription_params(args, info.context.cur_user),
         {:ok, updated} <- update_post_subscription(root, params, info) do
      {:ok, updated}
    else
      {:error, reason} -> CMS.ticket_subscription_error(reason)
    end
  end

  defp ticket_subscription_params(%{community: site, inner_id: inner_id} = args, actor) do
    case CMS.ticket_subscription_article(site, inner_id, actor) do
      {:ok, article} ->
        {:ok, Map.merge(args, %{article: article, option: :ticket_activity})}

      {:error, _} = error ->
        error
    end
  end

  @doc "从当前文章路径读取本人选项和原绑定。"
  def post_subscription_choice(_, args, %{context: %{cur_user: actor}}) do
    case Subs.post_choice(args.article, actor, args.option) do
      {:ok, %{current: current} = choice} -> {:ok, %{choice | current: present_choice(current)}}
      result -> result
    end
  end

  @doc "校验客户端回传的绑定与路径一致后提交本人命令。"
  def update_post_subscription(_, args, %{context: %{cur_user: actor}}) do
    with {id, ""} when id in 0..9_223_372_036_854_775_807 <- Integer.parse(args.subscription_id),
         {scope, ""} when scope in 1..9_223_372_036_854_775_807 <- Integer.parse(args.scope_ref),
         {:ok, %{scope_ref: ^scope}} <- Subs.post_choice(args.article, actor, args.option),
         request = Map.take(args, [:action, :revision, :option]),
         request = Map.merge(request, %{scope_ref: scope, subscription_id: id}),
         {:ok, result} <- Subs.update_post(args.article, actor, args.command_id, request) do
      receipt = %{
        subscription_id: result.receipt["subscription_id"],
        revision: result.receipt["revision"]
      }

      {:ok, %{receipt: receipt, current: present_choice(result.current)}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_subscription_request}
    end
  end

  defp present_choice(nil), do: nil

  defp present_choice(current) do
    %{
      subscription_id: current.subscription_id,
      revision: current.revision,
      email_enabled: current.email_enabled,
      paused: is_nil(current.condition_start)
    }
  end

  @doc "Subscribes the signed-in user to the resolved community."
  def subscribe_community(_root, ~m(community command_id)a, %{context: %{cur_user: cur_user}}) do
    CMS.subscribe_to_community(community, cur_user, command_id)
  end

  @doc "Removes the signed-in user's subscription to the resolved community."
  def unsubscribe_community(_root, ~m(community command_id)a, %{context: %{cur_user: cur_user}}) do
    CMS.unsubscribe_from_community(community, cur_user, command_id)
  end

  @doc "Pages community subscribers using the requested filter and optional viewer."
  def paged_community_subscribers(_root, %{community: community} = args, %{context: context}) do
    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      CMS.page_community_members(
        :subscribers,
        community,
        Map.get(args, :filter) || %{},
        pagi,
        Map.get(context, :cur_user)
      )
    end
  end

  @doc "Returns the number of tags associated with the parent community."
  def community_tags_count(root, _, _) do
    CMS.community_count_by_type(root, :community_tags)
  end
end
