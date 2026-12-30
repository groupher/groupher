defmodule GroupherServerWeb.Router do
  @moduledoc """
  Phoenix router for server-rendered health, OG, and GraphQL tooling endpoints.

      /
      /health
      /api/og-info
      /graphiql

  Frontend application routes are owned by the Next.js and TanStack Start apps;
  this router keeps only backend HTTP surfaces that Phoenix serves directly.

  Business position:

      HTTP client
        -> Phoenix Endpoint
        -> Router pipeline
        -> page / health / OG / Absinthe GraphQL
  """

  use GroupherServerWeb, :router

  alias GroupherServerWeb.GraphQL.Limits

  # Neither the route nor its implementation exists in a production release.
  if Application.compile_env(:groupher_server, :env) == :dev do
    post("/seed/graphql", GroupherServer.LocalTestUsers.Controller, :graphql, log: false)
    post("/seed/users", GroupherServer.LocalTestUsers.Controller, :execute, log: false)
  end

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:put_root_layout, html: {GroupherServerWeb.Layouts, :root})
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
  end

  scope "/", GroupherServerWeb do
    pipe_through(:browser)

    get("/", PageController, :home)
  end

  scope "/" do
    get("/health", GroupherServerWeb.Controller.Health, :show)
  end

  pipeline :api do
    plug(:accepts, ["json"])
    plug(GroupherServerWeb.Context)
  end

  pipeline :submission_asset do
    plug(GroupherServerWeb.Context)
  end

  scope "/api/docs/assets", log: false do
    pipe_through(:submission_asset)
    get("/:assetPublicRef", GroupherServerWeb.Controller.DocAsset, :show)
  end

  scope "/api/submission-attachments" do
    pipe_through(:submission_asset)

    get(
      "/:community/:root/:owner/:annotation",
      GroupherServerWeb.Controller.SubmissionAsset,
      :show
    )
  end

  scope "/api/annotation-images" do
    pipe_through(:submission_asset)

    get(
      "/:community/:root/:annotation/:variant",
      GroupherServerWeb.Controller.SubmissionAsset,
      :show
    )
  end

  pipeline :graph_no_store do
    plug(:no_store)
  end

  defp no_store(conn, _opts), do: Plug.Conn.put_resp_header(conn, "cache-control", "no-store")

  scope "/api" do
    pipe_through(:api)

    # get "/og-info", TodoController, only: [:index]
    # resources("/og-info", OG, only: [:index])
    get("/og-info", GroupherServerWeb.Controller.OG, :index)
  end

  pipeline :mcp_graphql do
    plug(:accepts, ["json"])
    plug(GroupherServerWeb.McpGraphqlContext)
  end

  scope "/mcp/graphql", log: false do
    pipe_through([:graph_no_store, :mcp_graphql])

    forward("/", GroupherServerWeb.CredentialGraphQL,
      schema: GroupherServerWeb.Schema,
      pipeline: {GroupherServerWeb.GraphQL.OneOfValidation, :plug_pipeline},
      analyze_complexity: true,
      token_limit: Limits.token_limit(:ordinary),
      max_complexity: Limits.max_complexity(:mcp)
    )
  end

  scope "/mcp/authorization", log: false do
    pipe_through(:graph_no_store)

    post("/", GroupherServerWeb.Controller.McpAuthorization, :check)
    post("/issue", GroupherServerWeb.Controller.McpAuthorization, :issue)
    delete("/", GroupherServerWeb.Controller.McpAuthorization, :cancel)
  end

  scope "/internal/monitor", log: false do
    pipe_through(:graph_no_store)

    post("/mcp-calls", GroupherServerWeb.Controller.McpMonitor, :record)
    post("/mcp-feedbacks", GroupherServerWeb.Controller.McpMonitor, :feedback)
  end

  scope "/api/docs/export", log: false do
    pipe_through(:graph_no_store)
    post("/prepare", GroupherServerWeb.Controller.DocExport, :prepare)
    post("/download", GroupherServerWeb.Controller.DocExport, :download)
  end

  scope "/internal/import", log: false do
    pipe_through(:graph_no_store)
    post("/archive/authorize", GroupherServerWeb.Controller.Import, :authorize_archive)
    post("/archive", GroupherServerWeb.Controller.Import, :archive)
    post("/plan", GroupherServerWeb.Controller.Import, :plan)
    post("/claim", GroupherServerWeb.Controller.Import, :claim)
    post("/complete", GroupherServerWeb.Controller.Import, :complete)
    post("/fail", GroupherServerWeb.Controller.Import, :fail)
    post("/assets", GroupherServerWeb.Controller.Import, :asset)
    post("/stage", GroupherServerWeb.Controller.Import, :stage)
    post("/resume", GroupherServerWeb.Controller.Import, :resume)
    post("/apply", GroupherServerWeb.Controller.Import, :apply)
  end

  scope "/internal/event-hub", log: false do
    pipe_through(:graph_no_store)
    post("/retry", GroupherServerWeb.Controller.EventHubRecovery, :retry)
  end

  pipeline :graphql do
    plug(:accepts, ["json"])
  end

  scope "/", log: false do
    pipe_through([:graph_no_store, :graphql])

    match(:*, "/graphql", GroupherServerWeb.GraphQL.Execute,
      schema: GroupherServerWeb.Schema,
      pipeline: {GroupherServerWeb.GraphQL.OneOfValidation, :plug_pipeline},
      token_limit: Limits.token_limit(:ordinary),
      analyze_complexity: true,
      max_complexity: Limits.max_complexity(:ordinary),
      community_max_complexity: Limits.max_complexity(:api)
    )
  end

  scope "/" do
    pipe_through(:graph_no_store)

    get("/graphiql", GroupherServerWeb.Controller.GraphQLPlayground, :show)
    match(:*, "/graphiql", GroupherServerWeb.Controller.GraphQLPlayground, :method_not_allowed)
  end
end
