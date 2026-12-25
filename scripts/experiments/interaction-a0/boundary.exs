Code.require_file("boundary-background.exs", __DIR__)

defmodule InteractionA0.BoundaryMigration do
  use Ecto.Migration

  def change do
    create table(:a0_boundary_events) do
      add(:event_id, :uuid, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:article_id, :uuid, null: false)
      add(:actor_id, :bigint, null: false)
      add(:fact_id, :bigint, null: false)
      add(:action, :text, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:dispatched, :boolean, null: false, default: false)
    end

    create(unique_index(:a0_boundary_events, [:operation_ref]))
    create(unique_index(:a0_boundary_events, [:event_id]))
    create(index(:a0_boundary_events, [:id], where: "dispatched=false"))
  end
end

defmodule InteractionA0.Boundary do
  @moduledoc """
  G1～G4 实验专用真实边界；不替换任何产品模块或路由。

      实验 GraphQL -> 原 Authorize/FrontDesk -> 原 Receipt/Gate -> 真实 Fact -> 可选可靠事件
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.ArticleUpvote
  alias CMS.Interactions.{CommandResult, Persist}
  alias CMS.Interactions.Reactions.UpvoteConfirmation, as: Confirmation

  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter

  def execute(article, actor, command_id, operation, group, opts \\ [])

  def execute(article, actor, command_id, :add, group, opts) when group in [:g1, :g2, :g3, :g4] do
    run_add(article, :add, actor, command_id, group, opts)
  end

  def execute(article, actor, command_id, :remove, group, opts)
      when group in [:g1, :g2, :g3, :g4] do
    run_remove(article, :remove, actor, command_id, group, opts)
  end

  @pipeline operation: :upvote_add,
            confirmation: Confirmation,
            target: :input,
            params: [:operation]
  receipt_pipeline run_add(input, operation, actor, command_id, group, opts) do
    gate(fn _ -> gate_target(input, actor) end)

    change(fn {article, eligible}, ref ->
      write_change(article, actor, operation, eligible, group, ref, opts)
    end)

    confirm(fn {article, fact} -> confirmation(article, operation, fact) end)
    present(fn confirmation -> present_result(confirmation, input, actor, command_id, group) end)
  end

  @pipeline operation: :upvote_remove,
            confirmation: Confirmation,
            target: :input,
            params: [:operation]
  receipt_pipeline run_remove(input, operation, actor, command_id, group, opts) do
    gate(fn _ -> gate_target(input, actor) end)

    change(fn {article, eligible}, ref ->
      write_change(article, actor, operation, eligible, group, ref, opts)
    end)

    confirm(fn {article, fact} -> confirmation(article, operation, fact) end)
    present(fn confirmation -> present_result(confirmation, input, actor, command_id, group) end)
  end

  defp gate_target(article, actor) do
    with {:ok, eligible} <- CMS.Gate.post_upvote_query(actor, article) do
      {:ok, {article, eligible}}
    end
  end

  defp write_change(article, actor, operation, eligible, group, ref, opts) do
    with {:ok, fact} <- change_fact(article, actor, operation, eligible),
         {:ok, _} <- record_event(group, article, actor, operation, ref, fact) do
      if opts[:fail_after_event], do: Repo.rollback(:injected_boundary_failure)
      {:ok, {article, fact}}
    end
  end

  defp confirmation(article, operation, fact) do
    {:ok,
     %Confirmation{
       data: %{
         "target_id" => article.id,
         "target_type" => "article",
         "operation" => Atom.to_string(operation),
         "outcome" => if(fact, do: "changed", else: "unchanged")
       }
     }}
  end

  defp present_result(%Confirmation{data: data}, article, actor, command_id, group) do
    outcome = if data["outcome"] == "changed", do: :changed, else: :unchanged
    canonical = article |> Map.put(:command_id, command_id) |> Map.put(:reaction_outcome, outcome)

    with {:ok, result} <- CommandResult.build({:ok, canonical}, actor) do
      active =
        Repo.exists?(
          from(f in ArticleUpvote, where: f.article_id == ^article.id and f.user_id == ^actor.id)
        )

      result = put_in(result, [:interaction_state, :viewer_has_upvoted], active)

      if group in [:g3, :g4] do
        case published_stats(article.id) do
          {:ok, stats} ->
            result =
              result
              |> put_in([:article_stats, :upvotes_count], stats.count)
              |> put_in([:article_stats, :interaction_revision], stats.revision)

            {:ok, result}

          {:error, _} = error ->
            error
        end
      else
        {:ok, result}
      end
    end
  end

  defp published_stats(target) do
    row =
      Repo.one(
        from(p in "a0_boundary_publications",
          left_join: s in "a0_boundary_stats",
          on: s.article_id == p.article_id,
          where: p.article_id == type(^target, Ecto.UUID),
          select: %{latest: p.revision, revision: s.revision, count: s.count}
        )
      )

    case row do
      nil ->
        {:ok, %{count: 0, revision: 0}}

      %{latest: 0, count: nil} ->
        {:ok, %{count: 0, revision: 0}}

      %{latest: revision, revision: revision, count: count} when is_integer(count) ->
        {:ok, %{count: count, revision: revision}}

      _ ->
        {:error, CMS.ErrorCat.command_result_unavailable()}
    end
  end

  defp change_fact(article, actor, :add, eligible) do
    time = DateTime.utc_now(:second)

    source =
      from(a in eligible,
        select: %{
          article_id: a.id,
          thread: a.thread,
          user_id: type(^actor.id, :id),
          inserted_at: type(^time, :utc_datetime),
          updated_at: type(^time, :utc_datetime)
        }
      )

    case Persist.insert_fact_id(
           ArticleUpvote,
           source,
           {:unsafe_fragment, "(user_id, article_id) WHERE article_id IS NOT NULL"},
           "upvote"
         ) do
      {:ok, nil} -> confirm_unchanged(article, actor, :add, eligible)
      result -> result
    end
  end

  defp change_fact(article, actor, :remove, eligible) do
    admitted = select(eligible, [a], a.id)

    query =
      from(f in ArticleUpvote,
        where: f.article_id == ^article.id and f.user_id == ^actor.id,
        where: f.article_id in subquery(admitted)
      )

    case Persist.delete_fact_id(query, "upvote") do
      {:ok, nil} -> confirm_unchanged(article, actor, :remove, eligible)
      result -> result
    end
  end

  defp confirm_unchanged(article, actor, operation, eligible) do
    absent = operation == :remove

    expected =
      from(a in exclude(eligible, :lock),
        left_join: f in ArticleUpvote,
        on: f.article_id == a.id and f.user_id == ^actor.id,
        where: is_nil(f.id) == ^absent
      )

    if Repo.exists?(expected) do
      {:ok, nil}
    else
      with {:ok, :pass} <- CMS.Gate.post_upvote_denial(actor, article) do
        {:error, CMS.Gate.ErrorCat.community_admission_changed()}
      end
    end
  end

  defp record_event(_group, _article, _actor, _operation, _ref, nil), do: {:ok, :unchanged}
  defp record_event(:g1, _article, _actor, _operation, _ref, _fact), do: {:ok, :diagnostic_only}

  defp record_event(group, article, actor, operation, ref, fact) when group in [:g2, :g3, :g4] do
    {1, _} =
      Repo.insert_all("a0_boundary_events", [
        %{
          event_id: Ecto.UUID.bingenerate(),
          operation_ref: Ecto.UUID.dump!(ref),
          article_id: Ecto.UUID.dump!(article.id),
          actor_id: actor.id,
          fact_id: fact,
          action: Atom.to_string(operation),
          occurred_at: DateTime.utc_now(),
          experiment_group: Atom.to_string(group),
          dispatched: false
        }
      ])

    {:ok, :recorded}
  end
end

defmodule InteractionA0.Schema do
  use Absinthe.Schema
  import_types(GroupherServerWeb.Schema, except: [:query, :mutation, :subscription])
  alias GroupherServerWeb.Middleware, as: M

  query do
    import_fields(:cms_queries)

    field :a0_probe, :boolean do
      resolve(fn _, _, _ -> {:ok, true} end)
    end
  end

  mutation do
    field :upvote_post, :article_reaction_result do
      arg(:article, non_null(:article_path_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, {:article, thread: :post})

      resolve(fn _, args, %{context: %{cur_user: actor, a0_group: group} = context} ->
        InteractionA0.Boundary.execute(args.article, actor, args.command_id, :add, group,
          fail_after_event: Map.get(context, :a0_fail_after_event, false)
        )
      end)
    end

    field :undo_upvote_post, :article_reaction_result do
      arg(:article, non_null(:article_path_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, {:article, thread: :post})

      resolve(fn _, args, %{context: %{cur_user: actor, a0_group: group} = context} ->
        InteractionA0.Boundary.execute(args.article, actor, args.command_id, :remove, group,
          fail_after_event: Map.get(context, :a0_fail_after_event, false)
        )
      end)
    end
  end

  def context(ctx), do: GroupherServerWeb.Schema.context(ctx)
  def plugins, do: GroupherServerWeb.Schema.plugins()

  def middleware(stack, field, object),
    do: GroupherServerWeb.Schema.middleware(stack, field, object)
end

defmodule InteractionA0.Endpoint do
  @moduledoc """
  六组实验共用的无监听 Plug 入口，保留正式 GraphQL 身份执行与预算模块。

      测试 HTTP 请求 -> RequestId/JSON parser -> GraphQL.Execute -> 选择实验或原 Schema
  """
  use Plug.Builder
  plug(GroupherServerWeb.RequestLogger)
  plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
  plug(:execute)

  defp execute(conn, _opts) do
    group = conn.private[:a0_group] || :g0
    schema = if group == :g0, do: GroupherServerWeb.Schema, else: InteractionA0.Schema

    opts =
      GroupherServerWeb.GraphQL.Execute.init(
        schema: schema,
        context: %{
          a0_group: group,
          a0_fail_after_event: conn.private[:a0_fail_after_event] || false
        },
        pipeline: {GroupherServerWeb.GraphQL.OneOfValidation, :plug_pipeline},
        token_limit: GroupherServerWeb.GraphQL.Limits.token_limit(:ordinary),
        analyze_complexity: true,
        max_complexity: GroupherServerWeb.GraphQL.Limits.max_complexity(:ordinary),
        community_max_complexity: GroupherServerWeb.GraphQL.Limits.max_complexity(:api)
      )

    GroupherServerWeb.GraphQL.Execute.call(conn, opts)
  end
end
