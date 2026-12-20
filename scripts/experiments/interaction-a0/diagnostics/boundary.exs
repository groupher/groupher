defmodule InteractionA0.Diagnostics.Boundary do
  @moduledoc """
  G1～G4 实验专用真实边界；不替换任何产品模块或路由。

      实验 GraphQL -> 原 Authorize/FrontDesk -> 原 Receipt/Gate -> 真实 Fact -> 可选可靠事件
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.ArticleUpvote
  alias CMS.Interactions.Persist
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

  defp present_result(confirmation, article, actor, command_id, _group) do
    InteractionA0.Diagnostics.CommandResult.build(confirmation, article, actor, command_id)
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
