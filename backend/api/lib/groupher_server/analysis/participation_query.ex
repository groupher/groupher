defmodule GroupherServer.Analysis.ParticipationQuery do
  @moduledoc """
  Resolves the requested article and binding through Gate before reading interaction
  counts or current identities. The path identifies the binding for the query.

      Article path -> Gate scope -> authorized binding -> participation projection
  """

  alias GroupherServer.{Analysis, CMS}

  @doc "Returns distinct account counts across the requested methods and scope."
  def counts(path, viewer, %{scope: scope} = opts) when scope in [:article, :binding] do
    with {:ok, {article, binding_id}} <- authorize(path, viewer, scope) do
      Analysis.Participation.counts(article, filters(opts, binding_id))
      |> Analysis.ErrorCat.report_result()
    end
  end

  @doc "Checks the current article roster grant on every request, including subsequent pages."
  def members(path, viewer, %{scope: scope} = opts) when scope in [:article, :binding] do
    with {:ok, {article, binding_id}} <- authorize(path, viewer, :participants) do
      Analysis.Participation.members(article, viewer, filters(opts, binding_id))
      |> Analysis.ErrorCat.report_result()
    end
  end

  defp authorize(path, viewer, range) do
    with {:ok, slugs} <- CMS.insights_granted_community_slugs(viewer) do
      CMS.resolve_insights_binding(path, viewer,
        insights_range: range,
        passport_granted_community_slugs: slugs
      )
    end
  end

  defp filters(opts, binding_id) do
    selected = Map.take(opts, [:from, :to, :method, :emotion, :pagi, :interval])
    if opts.scope == :binding, do: Map.put(selected, :binding_id, binding_id), else: selected
  end
end
