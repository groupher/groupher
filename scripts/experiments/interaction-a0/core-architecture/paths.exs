Code.require_file("article-stats-sql.exs", __DIR__)
Code.require_file("projection-sql.exs", __DIR__)
Code.require_file("boundary.exs", __DIR__)

defmodule InteractionA0.Diagnostics.CommandResult do
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.CommandResult
  alias CMS.Model.ArticleUpvote
  alias InteractionA0.Diagnostics.{ArticleStats, ProjectionQuery}
  import Ecto.Query

  def build(%{data: data}, article, actor, command_id) do
    variant = Process.get({__MODULE__, :variant}) || raise("diagnostic variant missing")
    outcome = if data["outcome"] == "changed", do: :changed, else: :unchanged
    canonical = article |> Map.put(:command_id, command_id) |> Map.put(:reaction_outcome, outcome)

    result =
      case variant do
        :thin_result ->
          {:ok,
           %{
             command_id: command_id,
             reaction_outcome: outcome,
             preview_requested: outcome == :changed
           }}

        :identity ->
          CommandResult.build({:ok, canonical}, actor)

        :stats ->
          result(canonical, actor, :legacy_private)

        :combined ->
          result(canonical, actor, :sql_private)

        :fact_fused ->
          result(canonical, actor, :fact_private)
      end

    with {:ok, result} <- result do
      if variant in [:fact_fused, :thin_result] do
        {:ok, result}
      else
        active =
          Repo.exists?(
            from(f in ArticleUpvote,
              where: f.article_id == ^article.id and f.user_id == ^actor.id
            )
          )

        {:ok, put_in(result, [:interaction_state, :viewer_has_upvoted], active)}
      end
    end
  end

  defp result(article, actor, private) do
    with {:ok, stats} <- ArticleStats.for_article(article, article.community),
         {:ok, interaction} <- private(article, actor, private) do
      {:ok,
       %{
         command_id: article.command_id,
         reaction_outcome: article.reaction_outcome,
         preview_requested: article.reaction_outcome == :changed,
         article_stats: stats,
         interaction_state: CMS.Interactions.Projection.article_state(stats, interaction)
       }}
    end
  end

  defp private(article, actor, :legacy_private) do
    case CMS.Interactions.viewer_state(article, actor) do
      {:error, _} = error -> error
      map when is_map(map) -> {:ok, map}
    end
  end

  defp private(article, actor, :sql_private),
    do: ProjectionQuery.article_command_state(article, actor)

  defp private(article, actor, :fact_private),
    do: ProjectionQuery.article_fact_state(article, actor)
end

defmodule InteractionA0.Diagnostics.FrontDesk do
  def call(resolution, _opts) do
    opts =
      if resolution.context.d12_variant == :original,
        do: [thread: :post],
        else: [thread: :post, view: :identity]

    GroupherServerWeb.Middleware.FrontDesk.call(resolution, {:article, opts})
  end
end

defmodule InteractionA0.Diagnostics.Schema do
  use Absinthe.Schema
  import_types(GroupherServerWeb.Schema, except: [:query, :mutation, :subscription])
  alias GroupherServerWeb.Middleware, as: M

  query do
    import_fields(:cms_queries)
  end

  mutation do
    field :upvote_post, :article_reaction_result do
      arg(:article, non_null(:article_path_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(InteractionA0.Diagnostics.FrontDesk)

      resolve(fn _, args, %{context: %{cur_user: actor, d12_variant: variant, a0_group: group} = context} ->
        module =
          if variant == :original do
            InteractionA0.Boundary
          else
            InteractionA0.Diagnostics.Boundary
          end

        module.execute(args.article, actor, args.command_id, :add, group,
          fail_after_event: Map.get(context, :d12_fail_after_fact, false)
        )
      end)
    end

    field :undo_upvote_post, :article_reaction_result do
      arg(:article, non_null(:article_path_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(InteractionA0.Diagnostics.FrontDesk)

      resolve(fn _, args, %{context: %{cur_user: actor, d12_variant: variant, a0_group: group} = context} ->
        module =
          if variant == :original do
            InteractionA0.Boundary
          else
            InteractionA0.Diagnostics.Boundary
          end

        module.execute(args.article, actor, args.command_id, :remove, group,
          fail_after_event: Map.get(context, :d12_fail_after_fact, false)
        )
      end)
    end
  end

  def context(ctx), do: GroupherServerWeb.Schema.context(ctx)
  def plugins, do: GroupherServerWeb.Schema.plugins()

  def middleware(stack, field, object),
    do: GroupherServerWeb.Schema.middleware(stack, field, object)
end

defmodule InteractionA0.Diagnostics.Endpoint do
  use Plug.Builder
  plug(GroupherServerWeb.RequestLogger)
  plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
  plug(:execute)

  defp execute(conn, _) do
    group = conn.private[:a0_group] || :g0
    variant = conn.private[:d12_variant] || :original
    key = {InteractionA0.Diagnostics.CommandResult, :variant}
    previous = Process.put(key, variant)
    schema = if group == :g0, do: GroupherServerWeb.Schema, else: InteractionA0.Diagnostics.Schema

    opts =
      GroupherServerWeb.GraphQL.Execute.init(
        schema: schema,
        context: %{
          a0_group: group,
          d12_variant: variant,
          d12_fail_after_fact: conn.private[:d12_fail_after_fact] || false
        },
        pipeline: {GroupherServerWeb.GraphQL.OneOfValidation, :plug_pipeline},
        token_limit: GroupherServerWeb.GraphQL.Limits.token_limit(:ordinary),
        analyze_complexity: true,
        max_complexity: GroupherServerWeb.GraphQL.Limits.max_complexity(:ordinary),
        community_max_complexity: GroupherServerWeb.GraphQL.Limits.max_complexity(:api)
      )

    try do
      GroupherServerWeb.GraphQL.Execute.call(conn, opts)
    after
      if previous, do: Process.put(key, previous), else: Process.delete(key)
    end
  end
end
