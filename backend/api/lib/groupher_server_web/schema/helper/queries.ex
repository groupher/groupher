defmodule GroupherServerWeb.Schema.Helper.Queries do
  @moduledoc """
  Reusable Absinthe query macros for thread lists, entries, and viewer state.

  Business position:

      Client
        -> Absinthe schema / Queries
        -> resolver or domain context
        -> GraphQL response
  """
  import Helper.Utils, only: [plural: 1, past_verb: 1]

  alias GroupherServer.CMS
  alias GroupherServer.Passport.GateAction, as: Action
  alias GroupherServerWeb.GraphQL.PagiCost
  alias GroupherServerWeb.Middleware, as: M
  alias GroupherServerWeb.Resolvers, as: R

  @threads CMS.list_configured_artiment_threads()
  @read_actions %{
    post: Action.post_read(),
    blog: Action.blog_read(),
    changelog: Action.changelog_read(),
    doc: Action.doc_read()
  }

  @doc "Declares pagination with the platform default or the field's existing execution policy."
  defmacro pagi(omitted_size \\ :platform, branch_size \\ :same) do
    callback =
      case {omitted_size, branch_size} do
        {:platform, :same} ->
          quote do: &PagiCost.calculate/2

        {omitted_size, branch_size} ->
          branch_size = if branch_size == :same, do: omitted_size, else: branch_size

          quote do
            PagiCost.with_defaults(unquote(omitted_size), unquote(branch_size))
          end
      end

    quote do
      arg(:pagi, :pagi_input)
      complexity(unquote(callback))
    end
  end

  @doc "Declares one paged publication query per thread for a user identified by login."
  defmacro published_article_queries do
    @threads
    |> Enum.map(fn thread ->
      quote do
        @desc unquote("List #{plural(thread)} published by the user with the given login.")
        field unquote(:"paged_published_#{plural(thread)}"),
              unquote(:"#{thread}_page") do
          @desc "Login of the author whose publications to list."
          arg(:login, non_null(:string))
          @desc "Filters and ordering for the article list."
          arg(:filter, :article_page_filter)
          @desc "Pagination parameters for this list."
          pagi()
          @desc "Article thread selected by this query."
          arg(:thread, unquote(:"#{thread}_thread"), default_value: unquote(thread))

          middleware(M.FrontDesk, :user)
          resolve(&R.Accounts.Profiles.paged_published_articles/3)
        end
      end
    end)
  end

  @doc "Declares a single-article lookup by community, thread and local ID for each thread."
  defmacro article_queries do
    @threads
    |> Enum.map(fn thread ->
      grant = Map.fetch!(@read_actions, thread)

      quote do
        @desc unquote("Read a #{thread} by its community, thread and local ID.")
        field unquote(thread), non_null(unquote(thread)) do
          meta(:open, true)

          middleware(M.Passport,
            action: unquote(grant),
            public: true,
            locator: [:article, :community]
          )

          @desc "Community, thread and local ID of the article."
          arg(:article, non_null(:article_path_input))

          resolve(fn root, args, info ->
            R.CMS.Articles.read_article(root, args, info, thread: unquote(thread))
          end)
        end
      end
    end)
  end

  @doc "Declares a paged query for users who performed the given article reaction."
  defmacro article_reacted_users_query(action, resolver) do
    quote do
      @desc unquote("List users who have #{past_verb(action)} the article.")
      field unquote(:"#{past_verb(action)}_users"), :user_page do
        @desc "Community, thread and local ID of the article."
        arg(:article, non_null(:article_path_input))
        @desc "Pagination parameters for this list."
        pagi()

        middleware(M.FrontDesk, :article)

        resolve(unquote(resolver))
      end
    end
  end
end
