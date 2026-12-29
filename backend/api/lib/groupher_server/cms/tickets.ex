defmodule GroupherServer.CMS.Tickets do
  @moduledoc """
  Public boundary for the dedicated Ticket read and command surfaces.

  `:ticket` remains outside ordinary Article operations. Callers enter here
  for Ticket queries, progress projections, and receipt-backed mutations.

      GraphQL or CMS caller
        -> Tickets facade
        -> Gate-scoped Query or receipt-backed Commands
  """

  alias GroupherServer.{Accounts, CMS}
  alias CMS.Model.Community
  alias CMS.Tickets.{Commands, Query, SourceFeedback}
  alias Accounts.Model.User

  @doc "Returns community-wide public Ticket and feedback counts."
  def board_feedback(community) do
    CMS.Tickets.FeedbackReads.snapshot(fn ->
      CMS.Tickets.FeedbackReads.board_summary(community)
    end)
  end

  @doc "Batches summaries across only the Tickets selected by the reader."
  def feedback_summaries(community, ids) do
    CMS.Tickets.FeedbackReads.snapshot(fn ->
      CMS.Tickets.FeedbackReads.ticket_summaries(community, ids)
    end)
  end

  @doc "Returns a Gate-scoped feedback directory page."
  def feedback_page(type, community, args, actor \\ nil) do
    CMS.Tickets.FeedbackReads.snapshot(fn ->
      CMS.Tickets.FeedbackDirectory.page(type, community, args, actor)
    end)
  end

  @doc "Returns one public Timeline page with scoped dependency edges."
  defdelegate timeline(community, args), to: Query

  @doc "Reads both directions of an internal Ticket dependency."
  defdelegate dependencies(community, id, actor), to: Query

  @doc "Returns the static page size for Ticket offset reads."
  defdelegate default_page_size(), to: Query

  @doc "Pages public User Tickets for one Community."
  def page_public(%Community{} = community, filter \\ %{}, pagi \\ nil) do
    Query.page_public(community, filter, pagi)
  end

  @doc "Pages internal User Tickets after Community and Ticket Gate admission."
  def page_internal(%Community{} = community, actor, filter \\ %{}, pagi \\ nil) do
    Query.page_internal(community, actor, filter, pagi)
  end

  @doc "Returns the public User Ticket selected by its Community number."
  def public_ticket(%Community{} = community, inner_id, viewer \\ nil) do
    Query.public(community, inner_id, viewer)
  end

  @doc "Returns one internal Ticket after read_internal Gate admission."
  def internal_ticket(%Community{} = community, ticket_id, %User{} = actor) do
    Query.internal(community, ticket_id, actor)
  end

  @doc "Pages internal Activity for one Ticket after Ticket Gate admission."
  def activity_internal(%Community{} = community, ticket_id, actor, pagi \\ nil) do
    Query.activity_internal(community, ticket_id, actor, pagi)
  end

  @doc "Returns enabled public Kanban columns from Ticket state."
  def grouped_public(%Community{} = community, pagi \\ nil) do
    Query.grouped_public(community, pagi)
  end

  @doc "Returns the internal User Ticket board after Ticket Gate admission."
  def grouped_internal(%Community{} = community, %User{} = actor, pagi \\ nil) do
    Query.grouped_internal(community, actor, pagi)
  end

  @doc "Returns the internal Ticket board with the supplied Ticket filters applied to each column."
  def grouped_internal(%Community{} = community, %User{} = actor, pagi, filter) do
    Query.grouped_internal(community, actor, pagi, filter)
  end

  @doc "Searches Ticket titles for actors with internal Ticket read permission."
  def search_internal(%Community{} = community, query, %User{} = actor, pagi \\ nil, type \\ nil) do
    Query.search_internal(community, query, actor, pagi, type)
  end

  @doc "Computes batched current public User Ticket progress for Post IDs."
  def post_progress(%Community{} = community, post_ids, viewer \\ nil) do
    Query.post_progress(community, post_ids, viewer)
  end

  @doc "Returns current public target projections for a batch of Activity Ticket IDs."
  def public_activity_targets(%Community{} = community, ticket_ids) when is_list(ticket_ids) do
    Query.public_activity_targets(community, ticket_ids)
  end

  @doc "Reads one public Post as fixed feedback facts for Ticket sources."
  def post_feedback(%Community{} = community, post_id) do
    SourceFeedback.post(community, post_id)
  end

  @doc "Returns public User Tickets linked to one Post in the supplied Community."
  def linked_tickets(%Community{} = community, post_id) do
    SourceFeedback.linked_tickets(community, post_id)
  end

  @doc "Unions the visible sources of one public User Ticket as fixed feedback facts."
  def ticket_feedback(%Community{} = community, ticket_id) do
    SourceFeedback.ticket(community, ticket_id)
  end

  @doc "Returns all internally readable User Tickets linked to one Post."
  def linked_to_post_internal(%Community{} = community, post_id, %User{} = actor) do
    Query.linked_to_post_internal(community, post_id, actor)
  end

  @doc "建单时的可选标题和摘要按 UTF-8 字节计量。省略字段时沿用来源内容。"
  def creation_limits, do: [title: [max: 200], digest: [max: 2000]]

  @doc "在建单事务前验证显式提交的标题和摘要，保留缺省值。"
  def validate_creation(attrs) when is_map(attrs) do
    changeset =
      Enum.reduce(
        creation_limits(),
        Ecto.Changeset.cast({%{}, %{title: :string, digest: :string}}, attrs, [:title, :digest],
          empty_values: []
        ),
        fn {key, [max: max]}, changeset ->
          Ecto.Changeset.validate_length(changeset, key, max: max, count: :bytes)
        end
      )

    if changeset.valid?, do: {:ok, attrs}, else: {:error, changeset}
  end

  @doc "Creates a public User Ticket from a public Post."
  def create_from_post(%Community{} = community, post_id, attrs, %User{} = actor, command_id) do
    with {:ok, attrs} <- validate_creation(attrs) do
      Commands.CreateFromPost.execute(community, post_id, attrs, actor, command_id)
    end
  end

  @doc "Creates a private Worker under a User Ticket."
  def create_worker(
        %Community{} = community,
        parent_id,
        attrs,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    with {:ok, attrs} <- validate_creation(attrs) do
      Commands.CreateWorker.execute(
        community,
        parent_id,
        attrs,
        expected_version,
        actor,
        command_id
      )
    end
  end

  @doc "Creates an internal Case Ticket."
  def create_case(%Community{} = community, attrs, %User{} = actor, command_id) do
    Commands.CreateCase.execute(community, attrs, actor, command_id)
  end

  @doc "Adds a User Ticket to a Case."
  def add_case_member(
        %Community{} = community,
        case_id,
        ticket_id,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.AddCaseMember.execute(
      community,
      case_id,
      ticket_id,
      expected_version,
      actor,
      command_id
    )
  end

  @doc "Removes a User Ticket from a Case."
  def remove_case_member(
        %Community{} = community,
        case_id,
        ticket_id,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.RemoveCaseMember.execute(
      community,
      case_id,
      ticket_id,
      expected_version,
      actor,
      command_id
    )
  end

  @doc "Links a parent-owned Worker as a Case's shared fix."
  def add_case_worker(
        %Community{} = community,
        case_id,
        worker_id,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.AddCaseWorker.execute(
      community,
      case_id,
      worker_id,
      expected_version,
      actor,
      command_id
    )
  end

  @doc "Replaces the users assigned to one Ticket."
  def set_assignees(
        %Community{} = community,
        ticket_id,
        user_logins,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.SetAssignees.execute(
      community,
      ticket_id,
      user_logins,
      expected_version,
      actor,
      command_id
    )
  end

  @doc "Replaces the internal Post tags assigned to one Ticket."
  def set_tags(
        %Community{} = community,
        ticket_id,
        tag_ids,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.SetTags.execute(community, ticket_id, tag_ids, expected_version, actor, command_id)
  end

  @doc "Replaces normalized version, operating system, and module facets."
  def set_facets(
        %Community{} = community,
        ticket_id,
        facets,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.SetFacets.execute(community, ticket_id, facets, expected_version, actor, command_id)
  end

  @doc "Moves a Ticket through its permitted work-state transitions."
  def transition(
        %Community{} = community,
        ticket_id,
        status,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.Transition.execute(community, ticket_id, status, expected_version, actor, command_id)
  end

  @doc "Moves a Ticket within or between work columns."
  def move_ticket(
        %Community{} = community,
        ticket_id,
        status,
        rank,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.Move.execute(community, ticket_id, status, rank, expected_version, actor, command_id)
  end

  @doc "Updates Ticket content, priority and planned dates."
  def update_ticket(
        %Community{} = community,
        ticket_id,
        attrs,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.Update.execute(community, ticket_id, attrs, expected_version, actor, command_id)
  end

  @doc "Appends an internal or public progress update using the expected Ticket version."
  def add_update(
        %Community{} = community,
        ticket_id,
        body,
        visibility,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.AddUpdate.execute(
      community,
      ticket_id,
      body,
      visibility,
      nil,
      nil,
      expected_version,
      actor,
      command_id
    )
  end

  @doc "Sets or removes one directed dependency at the successor Ticket."
  defdelegate set_dependency(community, ticket_id, attrs, expected_version, actor, command_id),
    to: Commands.SetDependency,
    as: :execute

  @doc "Replaces a prior progress update while checking both lifecycle and workflow versions."
  def add_update(
        %Community{} = community,
        ticket_id,
        body,
        visibility,
        supersedes_id,
        lifecycle_version,
        workflow_version,
        %User{} = actor,
        command_id
      ) do
    Commands.AddUpdate.execute(
      community,
      ticket_id,
      body,
      visibility,
      supersedes_id,
      lifecycle_version,
      workflow_version,
      actor,
      command_id
    )
  end

  @doc "Replaces a prior progress update using the legacy single-version contract."
  def add_update(
        %Community{} = community,
        ticket_id,
        body,
        visibility,
        supersedes_id,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.AddUpdate.execute(
      community,
      ticket_id,
      body,
      visibility,
      supersedes_id,
      nil,
      expected_version,
      actor,
      command_id
    )
  end

  @doc "Ensures a shared Article Draft workspace for a published User Ticket."
  def ensure_draft(
        %Community{} = community,
        ticket_id,
        lifecycle_version,
        %User{} = actor,
        command_id
      ) do
    Commands.EnsureDraft.execute(community, ticket_id, lifecycle_version, actor, command_id)
  end

  @doc "Saves the current Ticket Draft using Draft and Lifecycle versions."
  def save_draft(
        %Community{} = community,
        ticket_id,
        attrs,
        draft_version,
        lifecycle_version,
        %User{} = actor,
        command_id
      ) do
    Commands.SaveDraft.execute(
      community,
      ticket_id,
      attrs,
      draft_version,
      lifecycle_version,
      actor,
      command_id
    )
  end

  @doc "Publishes a reviewed Ticket Draft using Draft, Lifecycle, and workflow versions."
  def publish(
        %Community{} = community,
        ticket_id,
        reason,
        draft_version,
        lifecycle_version,
        workflow_version,
        %User{} = actor,
        command_id,
        expected_preview
      ) do
    Commands.Publish.execute(
      community,
      ticket_id,
      reason,
      draft_version,
      lifecycle_version,
      workflow_version,
      actor,
      command_id,
      expected_preview
    )
  end

  @doc "Moves a published Ticket to Draft using its Article Lifecycle version."
  def move_to_draft(
        %Community{} = community,
        ticket_id,
        reason,
        lifecycle_version,
        %User{} = actor,
        command_id
      ) do
    Commands.MoveToDraft.execute(
      community,
      ticket_id,
      reason,
      lifecycle_version,
      actor,
      command_id
    )
  end

  @doc "Links a typed source to a User Ticket; the first release accepts POST."
  def link_source(
        %Community{} = community,
        ticket_id,
        type,
        source_id,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.LinkSource.execute(
      community,
      ticket_id,
      type,
      source_id,
      expected_version,
      actor,
      command_id
    )
  end

  @doc "Unlinks a source relation by its TicketSource identity."
  def unlink_source(
        %Community{} = community,
        ticket_id,
        source_id,
        expected_version,
        %User{} = actor,
        command_id
      ) do
    Commands.UnlinkSource.execute(
      community,
      ticket_id,
      source_id,
      expected_version,
      actor,
      command_id
    )
  end
end
