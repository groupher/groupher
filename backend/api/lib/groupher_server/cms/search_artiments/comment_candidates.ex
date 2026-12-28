defmodule GroupherServer.CMS.SearchArtiments.CommentCandidates do
  @moduledoc """
  用当前 CMS 授权、逻辑绑定和正文版本批量确认评论候选。

      评论候选键与正文版本 -> 当前 Gate 和绑定 -> 公开结果定位
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo, Search}
  alias Accounts.Model.User
  alias CMS.Communities.Enable
  alias CMS.Gate.Context.Scope.Comment, as: CommentContext
  alias CMS.Model.{BindingInstance, Comment, CommentBody}
  alias CMS.SearchArtiments.Structured

  @doc "候选只能提供查找键和版本，返回字段均来自 CMS 权威行。"
  def confirm(query, %Search.Ctx{purpose: :global_search, actor: actor} = ctx, candidates)
      when (is_integer(actor) or is_nil(actor)) and is_list(candidates) and
             length(candidates) <= 128 do
    query.scopes
    |> Enum.filter(&(&1.selectors.type == :comment and &1.community in ctx.communities))
    |> Enum.group_by(& &1.selectors.thread, & &1.community)
    |> Enum.reduce_while({:ok, []}, fn {thread, refs}, {:ok, hits} ->
      case confirm_thread(thread, refs, query.filter, ctx, candidates) do
        {:ok, rows} -> {:cont, {:ok, rows ++ hits}}
        error -> {:halt, error}
      end
    end)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :source_unavailable}
  end

  def confirm(_, _, _), do: {:error, :capability_unavailable}

  defp confirm_thread(thread, refs, filter, ctx, candidates) do
    keys =
      for %{key: {:comment, ^thread, ref, scope}, revision: {version, hash}} <- candidates,
          is_binary(ref) and byte_size(ref) <= 19,
          {id, ""} <- [Integer.parse(ref)],
          id in 1..9_223_372_036_854_775_807,
          Integer.to_string(id) == ref do
        {id, scope, version, hash}
      end

    if keys == [] do
      {:ok, []}
    else
      actor = if is_integer(ctx.actor), do: %User{id: ctx.actor}
      query = CMS.Gate.scope(Comment, actor, :list, CommentContext.all_public())

      with %Ecto.Query{} <- query,
           {:ok, authorized} <-
             Search.filter_authorized(source(query, thread, refs, keys), filter, fields(), ctx) do
        {:ok, Enum.flat_map(Repo.all(authorized), &hit(&1, thread))}
      end
    end
  end

  defp source(gate, thread, refs, keys) do
    matches =
      Enum.reduce(keys, dynamic(false), fn {id, scope, version, hash}, previous ->
        dynamic(
          [comment: c, instance: i, body: body],
          ^previous or
            (c.id == ^id and i.id == ^scope and body.version == ^version and
               body.body_hash == ^hash)
        )
      end)

    from(
      [c, gate_comment_binding: b, gate_community: site, gate_comment_lifecycle: lifecycle] in gate,
      as: :comment,
      join: i in BindingInstance,
      as: :instance,
      on:
        i.physical_binding_id == b.id and i.article_id == b.article_id and
          i.community_id == b.community_id and i.community_ref == site.ref and is_nil(i.closed_at),
      join: body in CommentBody,
      as: :body,
      on: body.comment_id == c.id,
      left_join: dashboard in assoc(site, :dashboard),
      where: c.thread == ^thread and b.thread == ^thread and site.ref in ^refs,
      where: lifecycle.state == :visible,
      where: ^matches,
      select: %{
        id: c.id,
        inner_id: c.inner_id,
        author_id: c.author_id,
        scope_ref: i.id,
        community: site.slug,
        article_inner_id: b.inner_id,
        enable: dashboard.enable
      }
    )
  end

  defp fields do
    fields = Structured.specification().fields

    %{
      type: Map.put(fields.type, :source, {:predicate, &type_filter/2}),
      thread: Map.put(fields.thread, :source, {:field, :gate_comment_binding, :thread}),
      state:
        Map.put(fields.state, :source, {
          :predicate,
          &Structured.state_match(:gate_comment_lifecycle, &1, &2)
        }),
      inserted_at: Map.put(fields.inserted_at, :source, {:field, :comment, :inserted_at})
    }
  end

  defp type_filter(:eq, value), do: {:ok, dynamic(^(:comment == value))}
  defp type_filter(:in, values), do: {:ok, dynamic(^(:comment in values))}

  defp hit(row, thread) do
    if match?({:ok, _}, Enable.thread?(%{dashboard: %{enable: row.enable}}, thread)) do
      [
        row
        |> Map.drop([:enable, :community])
        |> Map.put(:key, {:comment, thread, Integer.to_string(row.id), row.scope_ref})
        |> Map.put(:path, %{
          community: row.community,
          thread: thread,
          inner_id: row.article_inner_id
        })
      ]
    else
      []
    end
  end
end
