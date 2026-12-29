defmodule GroupherServerWeb.Schema.CMS.Mutations.Ticket do
  @moduledoc """
  Declares Ticket mutations and their login, Passport and Community middleware.

      GraphQL Ticket mutation
        -> authorization middleware
        -> Ticket resolver and CMS command
  """

  use Helper.GqlSchemaSuite
  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action

  object :cms_ticket_mutations do
    @desc "Create a User Ticket Draft from a public Post"
    field :create_ticket_from_post, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        command_id: [uuid: true],
        post_id: [uuid: true],
        title: [max: 200],
        digest: [max: 2000]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:post_id, non_null(:id))
      arg(:title, :string)
      arg(:digest, :string)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_create())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.create_from_post/3)
    end

    @desc "Create a private Worker Ticket under a User Ticket"
    field :create_worker_ticket, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        parent_id: [uuid: true],
        title: [max: 200],
        digest: [max: 2000],
        expected_workflow_version: [min: 0]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:parent_id, non_null(:id))
      arg(:expected_workflow_version, non_null(:integer))
      arg(:title, :string)
      arg(:digest, :string)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_create())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.create_worker/3)
    end

    @desc "Create an internal Case Ticket"
    field :create_ticket_case, :ticket do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:title, non_null(:string))
      arg(:digest, :string)
      arg(:body, :string)
      arg(:member_ticket_id, :id)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_manage_case())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.create_case/3)
    end

    @desc "Transition Ticket work status with an expected version"
    field :transition_ticket, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        id: [uuid: true],
        expected_workflow_version: [min: 0]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:status, non_null(:ticket_status_enum))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_transition())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.transition/3)
    end

    @desc "Move a Ticket within or between work columns"
    field :move_ticket, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        id: [uuid: true],
        expected_workflow_version: [min: 0],
        rank: [min: 0]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:status, :ticket_status_enum)
      arg(:rank, non_null(:integer))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_transition())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.move/3)
    end

    @desc "Add or remove an advisory dependency on the successor Ticket."
    field :set_ticket_dependency, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        id: [uuid: true],
        expected_workflow_version: [min: 0],
        predecessor_id: [uuid: true]
      )

      arg(:community, non_null(:string))
      arg(:command_id, non_null(:id))
      arg(:id, non_null(:id))
      arg(:predecessor_id, non_null(:id))
      arg(:predecessor_endpoint, non_null(:ticket_endpoint))
      arg(:successor_endpoint, non_null(:ticket_endpoint))
      arg(:present, non_null(:boolean))
      arg(:expected_workflow_version, non_null(:integer))
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_update())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.set_dependency/3)
    end

    @desc "Update Ticket priority or planned dates"
    field :update_ticket, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        id: [uuid: true],
        expected_workflow_version: [min: 0],
        priority: [min: 0, max: 3],
        planned_start_at: [nullable: true],
        planned_end_at: [nullable: true],
        any: [:priority, :planned_start_at, :planned_end_at]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:priority, :integer)
      arg(:planned_start_at, :datetime)
      arg(:planned_end_at, :datetime)
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_update())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.update/3)
    end

    @desc "Create a content Draft workspace for an already published Ticket"
    field :ensure_ticket_draft, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        id: [uuid: true],
        expected_lifecycle_version: [min: 0]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:expected_lifecycle_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_update())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.ensure_draft/3)
    end

    @desc "Save the Ticket content Draft with Draft and Lifecycle versions"
    field :save_ticket_draft, :ticket do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:content, non_null(:ticket_content_input))
      arg(:revision, non_null(:integer))
      arg(:expected_lifecycle_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_update())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.save_draft/3)
    end

    @desc "Publish the reviewed Ticket Draft with all three expected versions"
    field :publish_ticket, :ticket do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:expected_preview, non_null(:string))
      arg(:reason, non_null(:string))
      arg(:revision, non_null(:integer))
      arg(:expected_lifecycle_version, non_null(:integer))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_manage_visibility())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.publish/3)
    end

    @desc "Move a published Ticket to Draft with its lifecycle version"
    field :move_ticket_to_draft, :ticket do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:reason, non_null(:string))
      arg(:expected_lifecycle_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_manage_visibility())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.move_to_draft/3)
    end

    @desc "Append an internal or public Ticket progress update"
    field :add_ticket_update, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        command_id: [uuid: true],
        id: [uuid: true],
        body: [min: 1, max: 4000, nonblank: true],
        visibility: [only: [:internal]],
        supersedes_id: [uuid: true],
        expected_lifecycle_version: [forbidden: true],
        expected_workflow_version: [min: 0]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      arg(:body, non_null(:string))
      arg(:visibility, non_null(:ticket_update_visibility_enum))
      arg(:supersedes_id, :id)
      arg(:expected_lifecycle_version, :integer)
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_update())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.add_update/3)
    end

    @desc "Link a visible article or comment to a User Ticket"
    field :link_ticket_source, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        ticket_id: [uuid: true],
        expected_workflow_version: [min: 0],
        source_id: [forbidden: true],
        source_path: [required: true, parent_number: [min: 1], comment_number: [min: 1]]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:ticket_id, non_null(:id))
      arg(:type, non_null(:ticket_source_type_enum))
      arg(:source_id, :id)
      arg(:source_path, :ticket_source_path_input)
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_link_source())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.link_source/3)
    end

    @desc "Unlink a TicketSource relation by its relation ID"
    field :unlink_ticket_source, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        ticket_id: [uuid: true],
        expected_workflow_version: [min: 0],
        source_id: [uuid: true]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:ticket_id, non_null(:id))
      arg(:source_id, non_null(:id))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_link_source())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.unlink_source/3)
    end

    @desc "Add a User Ticket to a Case"
    field :add_ticket_case_member, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        case_id: [uuid: true],
        expected_workflow_version: [min: 0],
        ticket_id: [uuid: true]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:case_id, non_null(:id))
      arg(:ticket_id, non_null(:id))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_manage_case())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.add_case_member/3)
    end

    @desc "Remove a User Ticket from a Case"
    field :remove_ticket_case_member, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        case_id: [uuid: true],
        expected_workflow_version: [min: 0],
        ticket_id: [uuid: true]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:case_id, non_null(:id))
      arg(:ticket_id, non_null(:id))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_manage_case())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.remove_case_member/3)
    end

    @desc "Reference a member-owned Worker as a shared Case fix"
    field :add_ticket_case_worker, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        case_id: [uuid: true],
        expected_workflow_version: [min: 0],
        worker_id: [uuid: true]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:case_id, non_null(:id))
      arg(:worker_id, non_null(:id))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_manage_case())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.add_case_worker/3)
    end

    @desc "Replace assigned Community Admins on a Ticket"
    field :set_ticket_assignees, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        ticket_id: [uuid: true],
        expected_workflow_version: [min: 0],
        assignee_logins: [max: 50, item: [min: 1, max: 100, nonblank: true]]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:ticket_id, non_null(:id))
      arg(:assignee_logins, non_null(list_of(non_null(:string))))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_assign())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.set_assignees/3)
    end

    @desc "Replace internal Post tags on a Ticket"
    field :set_ticket_tags, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        ticket_id: [uuid: true],
        expected_workflow_version: [min: 0],
        tag_ids: [max: 50, item: [min: 1]]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:ticket_id, non_null(:id))
      arg(:tag_ids, non_null(list_of(non_null(:integer))))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_update())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.set_tags/3)
    end

    @desc "Replace normalized internal Ticket facets"
    field :set_ticket_facets, :ticket do
      meta(:public_contract, true)

      meta(:public_limits,
        community: [min: 1, max: 128, nonblank: true],
        command_id: [uuid: true],
        ticket_id: [uuid: true],
        expected_workflow_version: [min: 0],
        facets: [
          max: 50,
          item: [
            key: [min: 1, max: 100, nonblank: true],
            value: [min: 1, max: 200, nonblank: true]
          ]
        ]
      )

      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:ticket_id, non_null(:id))
      arg(:facets, non_null(list_of(non_null(:ticket_facet_input))))
      arg(:expected_workflow_version, non_null(:integer))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_update())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.set_facets/3)
    end
  end
end
