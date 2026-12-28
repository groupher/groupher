defmodule GroupherServerWeb.Schema do
  @moduledoc """
  Root Absinthe schema assembling Groupher's account, CMS, analysis, and helper APIs.

  Business position:

      HTTP / WebSocket client
        -> Phoenix endpoint
        -> Schema
        -> web or domain boundary
  """
  use Absinthe.Schema
  import GroupherServerWeb.Schema.Helper.Imports

  alias GroupherServerWeb.Middleware, as: M
  alias GroupherServerWeb.Schema.{Account, AlertWall, Analysis, CMS, Helper, ReviewBot}

  import_types(Absinthe.Type.Custom)

  # utils
  import_types(Helper.Metrics)

  # account
  import_types(Account.Spec)
  import_types(Account.Queries)
  import_types(Account.Mutations)
  import_types(Account.Email)

  # cms
  import_types(CMS.Widgets)
  import_types(CMS.WidgetPublic)
  import_types(CMS.Credentials)
  import_types(CMS.Spec)
  import_types(CMS.Logs)
  import_types(GroupherServerWeb.Schema.Monitor.Mcp)
  import_types(GroupherServerWeb.Schema.Monitor.Logs)
  import_types(GroupherServerWeb.Schema.Monitor.Api)
  import_types(GroupherServerWeb.Schema.Monitor.Presentation)
  import_types(GroupherServerWeb.Schema.Monitor.Sources)
  import_types(CMS.Admin.Spec)
  import_types(CMS.CoAuthor.Spec)
  import_types(CMS.Review.Spec)
  import_types(CMS.Review.Mutations)
  import_types(CMS.Press.Spec)
  import_types(CMS.Press.Queries)
  import_types(CMS.Press.Mutations)
  import_types(Analysis.Spec)
  import_types(AlertWall.Spec)
  import_types(AlertWall.Queries)
  import_types(AlertWall.Mutations)
  import_types(ReviewBot.Spec)
  import_types(ReviewBot.Queries)
  import_types(ReviewBot.Mutations)
  import_types(CMS.Import.Spec)
  import_types(CMS.Queries)
  import_types(CMS.Review.Queries)
  import_types(CMS.Import)
  import_types(CMS.Mutations.Community)
  import_types(CMS.Mutations.CommunityAdmins)
  import_types(CMS.Mutations.CommunityTrash)
  import_types(CMS.Mutations.ArticleCoAuthors)
  import_types(CMS.Mutations.Operation)

  import_types(CMS.Mutations.Comment)
  import_types(CMS.Mutations.Dashboard)
  import_types(CMS.Mutations.DocTree)
  import_types(CMS.Mutations.Ticket)

  import_article_fields(:mutations, :module)

  query do
    import_fields(:widget_management_queries)
    import_fields(:widget_public_queries)
    import_fields(:credential_queries)
    import_fields(:account_queries)
    import_fields(:account_email_queries)
    import_fields(:cms_queries)
    import_fields(:cms_review_queries)
    import_fields(:cms_press_queries)
    import_fields(:cms_import_queries)
    import_fields(:alert_wall_queries)
    import_fields(:review_bot_queries)
    import_fields(:monitor_mcp_queries)
    import_fields(:monitor_logs_queries)
    import_fields(:monitor_api_queries)
    import_fields(:monitor_source_queries)
  end

  mutation do
    # account
    import_fields(:widget_management_mutations)
    import_fields(:credential_mutations)
    import_fields(:monitor_mcp_mutations)
    import_fields(:account_mutations)
    import_fields(:account_email_mutations)
    # cms
    import_fields(:cms_mutation_community)
    import_fields(:cms_community_admin_mutations)
    import_fields(:cms_community_trash_mutations)
    import_fields(:cms_article_co_author_mutations)
    import_fields(:cms_operation_mutations)

    import_article_fields(:mutations)

    import_fields(:cms_comment_mutations)
    import_fields(:cms_ticket_mutations)
    import_fields(:cms_dsb_mutations)
    import_fields(:cms_press_mutations)
    import_fields(:cms_doc_tree_mutations)
    import_fields(:cms_import_mutations)
    import_fields(:cms_review_mutations)
    import_fields(:review_bot_mutations)
    import_fields(:alert_wall_mutations)
  end

  @doc "Appends result and error formatting to each field's middleware chain."
  def middleware(middleware, field, object) do
    chain =
      track_seed_mutation(middleware, field.identifier, object.identifier) ++
        [M.GQLResultFmt, M.ChangesetErrors, M.GeneralError]

    if object.identifier in [:query, :mutation] do
      chain =
        Enum.flat_map(chain, fn
          {{Absinthe.Resolution, :call}, _} = resolver ->
            [{M.CredentialFieldAudit, :record}, resolver]

          {Absinthe.Resolution, _} = resolver ->
            [{M.CredentialFieldAudit, :record}, resolver]

          middleware ->
            [middleware]
        end)

      action = GroupherServerWeb.Schema.ApiFields.action!(object.identifier, field, middleware)

      [
        {M.LoggerScope, :begin},
        {M.AuthorizeApiField, action},
        {M.CredentialFieldAudit, :capture_mcp}
      ] ++
        chain ++ [{M.CredentialFieldAudit, :record}, {M.LoggerScope, :reset}]
    else
      chain
    end
  end

  if Application.compile_env(:groupher_server, :env) == :dev do
    defp track_seed_mutation(middleware, field, :mutation) do
      if field in GroupherServer.Seed.GraphQLOperations.fields() do
        Enum.map(middleware, fn
          {{Absinthe.Resolution, :call}, resolver} ->
            {GroupherServer.Seed.GraphQLOperations, resolver}

          {Absinthe.Resolution, resolver} ->
            {GroupherServer.Seed.GraphQLOperations, resolver}

          other ->
            other
        end)
      else
        middleware
      end
    end
  end

  defp track_seed_mutation(middleware, _, _), do: middleware

  @doc "Enables batched Dataloader resolution alongside Absinthe's default plugins."
  def plugins do
    [
      GroupherServerWeb.GraphQL.ApiObservation,
      Absinthe.Middleware.Dataloader | Absinthe.Plugin.defaults()
    ]
  end

  @doc "Builds a fresh loader with Accounts and CMS sources for one GraphQL request."
  def dataloader do
    alias GroupherServer.{Accounts, CMS}

    Dataloader.new()
    |> Dataloader.add_source(Accounts, Accounts.dataloader_source())
    |> Dataloader.add_source(CMS, CMS.dataloader_source())
  end

  @doc "Builds the authorization actor and Dataloader for this GraphQL operation."
  def context(ctx) do
    ctx
    |> Map.put(:actor, GroupherServer.Auth.actor_from_context(ctx))
    |> Map.delete(:credential)
    |> Map.put(:loader, dataloader())
  end
end
