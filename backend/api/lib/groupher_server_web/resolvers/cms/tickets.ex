defmodule GroupherServerWeb.Resolvers.CMS.Tickets do
  @moduledoc """
  Adapts GraphQL Ticket arguments and authenticated context to the CMS facade.

      GraphQL field arguments and context
        -> Ticket resolver
        -> CMS.Tickets query or command result
  """

  alias GroupherServer.{Accounts, CMS}
  alias CMS.Model.Community
  alias Accounts.Model.User

  @doc "Batches the nested field across Ticket cards and the three Kanban columns."
  def feedback_summary(%{community: community, article: %{id: id}}, _, _) do
    Absinthe.Resolution.Helpers.batch({CMS, :list_ticket_feedback_summaries, community}, id, fn
      {:ok, summaries} -> {:ok, Map.fetch!(summaries, id)}
      {:error, _} = error -> error
    end)
  end

  @doc "Reads the entire public feedback board."
  def board_feedback(_, args, _), do: CMS.ticket_board_feedback(args.community)

  @doc "Returns one public feedback sources page."
  def feedback_sources(_, args, %{context: context}) do
    CMS.page_ticket_feedback(:sources, args.community, args, context[:cur_user])
  end

  @doc "按当前用户的来源名单权限返回一页互动用户。"
  def feedback_participants(_, args, %{context: context}) do
    CMS.page_ticket_feedback(:participants, args.community, args, context[:cur_user])
  end

  @doc "在已经授权的来源内核验用户关联。"
  def feedback_participant_sources(_, args, %{context: context}) do
    CMS.page_ticket_feedback(:participant_sources, args.community, args, context[:cur_user])
  end

  @doc "Returns one public feedback source tickets page."
  def feedback_source_tickets(_, args, _) do
    CMS.page_ticket_feedback(:source_tickets, args.community, args)
  end

  @doc "Reads a window of visible Ticket schedules."
  def timeline(_, args, _), do: CMS.page_ticket_timeline(args.community, args)

  @doc "Loads an internal Ticket's dependency neighborhood."
  def dependencies(_, args, %{context: %{cur_user: %User{} = actor} = context}) do
    CMS.list_ticket_dependencies(args.community, args.id, actor) |> bounded_links(context)
  end

  @doc "Changes an advisory scheduling dependency."
  def set_dependency(_, args, %{context: %{cur_user: %User{} = actor}}) do
    attrs =
      Map.take(args, [:predecessor_id, :predecessor_endpoint, :successor_endpoint, :present])

    CMS.set_ticket_dependency(
      args.community,
      args.id,
      attrs,
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Resolves the public three-column Ticket Kanban."
  def grouped_public(_root, %{community: %Community{} = community} = args, _info) do
    CMS.list_grouped_public_tickets(community, Map.get(args, :pagi))
  end

  @doc "Resolves the internal three-column Ticket Kanban."
  def grouped_internal(_root, %{community: %Community{} = community} = args, %{
        context: %{cur_user: %User{} = actor}
      }) do
    CMS.list_grouped_internal_tickets(
      community,
      actor,
      Map.get(args, :pagi),
      Map.get(args, :filter) || %{}
    )
  end

  @doc "Resolves a public User Ticket page."
  def page_public(_root, %{community: %Community{} = community} = args, _info) do
    CMS.page_public_tickets(community, Map.get(args, :filter) || %{}, Map.get(args, :pagi))
  end

  @doc "Resolves one internal User Ticket page."
  def page_internal(_root, %{community: %Community{} = community} = args, %{
        context: %{actor: actor}
      }) do
    CMS.page_internal_tickets(
      community,
      actor,
      Map.get(args, :filter) || %{},
      Map.get(args, :pagi)
    )
  end

  @doc "Resolves a public User Ticket by Community number."
  def public_ticket(_root, %{community: %Community{} = community, inner_id: inner_id}, _info) do
    CMS.public_ticket(community, inner_id)
  end

  @doc "Resolves an internal Ticket by stable Article id."
  def internal_ticket(_root, %{community: %Community{} = community, id: id}, %{
        context: %{cur_user: %User{} = actor}
      }) do
    CMS.internal_ticket(community, to_string(id), actor)
  end

  @doc "Resolves one paginated internal Ticket Activity stream."
  def activity(%{public_query: true}, _args, _info), do: {:ok, nil}

  def activity(%{article: %{id: ticket_id}, community: %Community{} = community}, args, %{
        context: %{actor: actor}
      }) do
    CMS.page_internal_ticket_activity(community, ticket_id, actor, Map.get(args, :pagi))
  end

  @doc "Resolves an internal title-prefix search."
  def search_internal(_root, %{community: %Community{} = community} = args, %{
        context: %{cur_user: %User{} = actor}
      }) do
    CMS.search_internal_tickets(
      community,
      args.query,
      actor,
      Map.get(args, :pagi),
      Map.get(args, :type)
    )
  end

  @doc "Resolves batched public progress records for Post Community numbers."
  def post_progress(_root, %{community: %Community{} = community, post_inner_ids: ids}, _info) do
    with {:ok, progress} <- CMS.post_ticket_progress(community, ids) do
      {:ok,
       Enum.map(progress, fn {post_inner_id, values} ->
         Map.put(values, :post_inner_id, post_inner_id)
       end)}
    end
  end

  @doc "Resolves internally visible User Tickets linked to one Post."
  def linked_to_post_internal(
        _root,
        %{community: %Community{} = community, post_id: post_id},
        %{context: %{cur_user: %User{} = actor} = context}
      ) do
    CMS.list_internal_tickets_linked_to_post(community, to_string(post_id), actor)
    |> bounded_links(context)
  end

  defp bounded_links({:ok, entries}, %{public_operation: _}) when length(entries) > 100 do
    {:error, "More than 100 relations. Narrow the requested resource."}
  end

  defp bounded_links(result, _), do: result

  @doc "Creates a User Ticket from one public Post."
  def create_from_post(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.create_ticket_from_post(
      args.community,
      to_string(args.post_id),
      Map.take(args, [:title, :digest]),
      actor,
      args.command_id
    )
  end

  @doc "Creates a private Worker under a User Ticket."
  def create_worker(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.create_ticket_worker(
      args.community,
      to_string(args.parent_id),
      Map.take(args, [:title, :digest]),
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Creates a Case Ticket with an internal content snapshot."
  def create_case(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.create_ticket_case(
      args.community,
      Map.take(args, [:title, :digest, :body, :member_ticket_id]),
      actor,
      args.command_id
    )
  end

  @doc "Applies a versioned work-state transition."
  def transition(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.transition_ticket(
      args.community,
      to_string(args.id),
      args.status,
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Moves a Ticket within or between work columns."
  def move(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.move_ticket(
      args.community,
      to_string(args.id),
      Map.get(args, :status),
      args.rank,
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Updates Ticket priority and planned dates."
  def update(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.update_ticket(
      args.community,
      to_string(args.id),
      Map.take(args, [:priority, :planned_start_at, :planned_end_at]),
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Ensures the shared Ticket Draft workspace."
  def ensure_draft(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.ensure_ticket_draft(
      args.community,
      to_string(args.id),
      args.expected_lifecycle_version,
      actor,
      args.command_id
    )
  end

  @doc "Saves a shared Ticket Draft."
  def save_draft(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    content = Map.take(args.content, [:title, :digest])

    content =
      if Map.has_key?(args.content, :body),
        do: Map.put(content, :body_bag, args.content.body),
        else: content

    CMS.save_ticket_draft(
      args.community,
      to_string(args.id),
      content,
      args.revision,
      args.expected_lifecycle_version,
      actor,
      args.command_id
    )
  end

  @doc "Publishes a reviewed Ticket Draft."
  def publish(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.publish_ticket(
      args.community,
      to_string(args.id),
      args.reason,
      args.revision,
      args.expected_lifecycle_version,
      args.expected_workflow_version,
      actor,
      args.command_id,
      args.expected_preview
    )
  end

  @doc "Moves a Ticket into Article Draft state."
  def move_to_draft(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.move_ticket_to_draft(
      args.community,
      to_string(args.id),
      args.reason,
      args.expected_lifecycle_version,
      actor,
      args.command_id
    )
  end

  @doc "Appends an internal or public progress update."
  def add_update(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.add_ticket_update(
      args.community,
      to_string(args.id),
      args.body,
      args.visibility,
      Map.get(args, :supersedes_id),
      Map.get(args, :expected_lifecycle_version),
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Links one supported typed source to a User Ticket."
  def link_source(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.link_ticket_source(
      args.community,
      to_string(args.ticket_id),
      args.type,
      %{source_id: args[:source_id], source_path: args[:source_path]},
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Unlinks one TicketSource relation."
  def unlink_source(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.unlink_ticket_source(
      args.community,
      to_string(args.ticket_id),
      to_string(args.source_id),
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Adds a User Ticket to a Case."
  def add_case_member(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.add_ticket_case_member(
      args.community,
      to_string(args.case_id),
      to_string(args.ticket_id),
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Removes a User Ticket from a Case."
  def remove_case_member(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.remove_ticket_case_member(
      args.community,
      to_string(args.case_id),
      to_string(args.ticket_id),
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "References a Case member-owned Worker as a shared fix."
  def add_case_worker(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.add_ticket_case_worker(
      args.community,
      to_string(args.case_id),
      to_string(args.worker_id),
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Replaces assigned Community Admins on a Ticket."
  def set_assignees(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.set_ticket_assignees(
      args.community,
      to_string(args.ticket_id),
      args.assignee_logins,
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Replaces internal Ticket tags."
  def set_tags(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.set_ticket_tags(
      args.community,
      to_string(args.ticket_id),
      args.tag_ids,
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end

  @doc "Replaces normalized Ticket facets."
  def set_facets(_root, args, %{context: %{cur_user: %User{} = actor}}) do
    CMS.set_ticket_facets(
      args.community,
      to_string(args.ticket_id),
      args.facets,
      args.expected_workflow_version,
      actor,
      args.command_id
    )
  end
end
