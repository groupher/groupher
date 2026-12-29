defmodule GroupherServer.CMS.Comments.ResourceCommentProof do
  @moduledoc """
  只读复核顶层评论订阅的原事件、范围及当前生命周期。

      原 Match -> 原开放事件 -> 当前绑定及评论可见性
  """

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.PostPublications
  alias CMS.Comments.NoticeFact

  alias CMS.Model.{
    BindingInstance,
    Comment,
    CommentBody,
    CommentLifecycle,
    CommentReviewBlock,
    PostPublication
  }

  alias EventHub.Model.Event

  @doc "批量核对原扫描与开放事件。调用者仍以收件人 Gate 判定披露。"
  def read(matches) do
    scopes = Enum.map(matches, & &1.scope_ref)
    comment_ids = Enum.map(matches, &comment_id/1)
    sources = Enum.map(matches, & &1.source_event_id)

    rows =
      Repo.all(
        from(s in Event,
          join: opened in Event,
          on: opened.id == s.causation_id and opened.type == "post_comment_opened",
          join: scope in BindingInstance,
          on:
            scope.id in ^scopes and
              fragment("?->>'scope_ref' = CAST(? AS text)", s.payload, scope.id),
          join: publication in PostPublication,
          on: publication.scope_ref == scope.id,
          join: comment in Comment,
          as: :resource_comment,
          on:
            comment.id in ^comment_ids and
              fragment("?->>'comment_id' = CAST(? AS text)", opened.payload, comment.id),
          left_join: lifecycle in CommentLifecycle,
          on: lifecycle.comment_id == comment.id,
          left_join: body in CommentBody,
          on: body.comment_id == comment.id,
          where:
            s.id in ^sources and s.type == "subs_post_resource_scan" and s.payload_version == 1 and
              s.suboperation_ref == "first",
          select:
            {s, opened, scope, publication, comment, lifecycle.state, body,
             exists(
               from(block in CommentReviewBlock,
                 where:
                   block.comment_id == parent_as(:resource_comment).id and
                     is_nil(block.community_id) and
                     is_nil(block.resolved_at),
                 select: 1
               )
             )}
        )
      )

    refs = Enum.map(rows, fn {_, _, _, publication, _, _, _, _} -> publication.occurrence_ref end)

    registry = NoticeFact.registry!()

    with {:ok, states} <- PostPublications.verify(refs) do
      by_source = Map.new(rows, fn {source, _, _, _, _, _, _, _} = row -> {source.id, row} end)
      proofs(matches, by_source, states, registry)
    end
  end

  defp comment_id(match) do
    case Integer.parse(match.resource_occurrence) do
      {id, ""} when id > 0 -> id
      _ -> 0
    end
  end

  defp proofs(matches, rows, states, registry) do
    Enum.reduce_while(matches, {:ok, %{}}, fn match, {:ok, acc} ->
      with {source, opened, scope, publication, comment, lifecycle, body, held} <-
             rows[match.source_event_id],
           true <- opened.payload_version == 1,
           {:ok, event} <- EventHub.verify_source(registry, opened),
           true <- original?(match, source, event, scope, publication, comment, body),
           %{status: state} when state in [:public, :terminated, :unavailable] <-
             states[publication.occurrence_ref],
           {:ok, access} <- access(state, lifecycle, held) do
        access =
          if Subs.verify_membership(match, %{
               community_id: scope.community_id,
               private_boundary: source.payload["private_boundary"]
             }) == {:ok, :eligible},
             do: access,
             else: :terminated

        proof = %{access: access, actor_id: event.payload.actor_id, match: match}
        {:cont, {:ok, Map.put(acc, match.match_ref, proof)}}
      else
        _ -> {:halt, {:error, :resource_unverified}}
      end
    end)
  end

  defp original?(match, source, event, scope, publication, comment, body) do
    data = event.payload
    scan = source.payload

    data.comment_id == comment.id and comment.root_comment_id == nil and
      data.actor_id == comment.author_id and data.article_ref == comment.article_id and
      data.scope_ref == scope.id and data.physical_binding_id == scope.physical_binding_id and
      scope.article_id == data.article_ref and comment.thread == :post and
      match.scope_ref == scope.id and match.resource_scope_ref == scope.id and
      match.community_ref == scope.community_ref and match.target_ref == scope.article_id and
      match.private_boundary == scan["private_boundary"] and
      is_nil(publication.private_boundary) == is_nil(match.private_boundary) and
      match.selection_ref == publication.selection_ref and
      match.occurrence_ref == event.id and scan["origin_ref"] == event.id and
      match.resource_occurrence == Integer.to_string(comment.id) and
      match.operation_ref == event.meta.operation_ref and
      source.operation_ref == match.operation_ref and
      DateTime.compare(match.occurred_at, event.meta.occurred_at) == :eq and
      DateTime.compare(source.occurred_at, match.occurred_at) == :eq and
      scan["target_ref"] == scope.article_id and scan["community_ref"] == scope.community_ref and
      scan["boundary"] == match.rule_boundary and scan["generation"] == match.post_generation and
      scan["enabled_from"] == match.post_enabled_from_boundary and original_body?(body, data)
  end

  defp original_body?(%CommentBody{} = body, data) do
    body.version > data.selection_ref or
      (body.version == data.selection_ref and body.body_hash == data.body_hash)
  end

  defp original_body?(_, _), do: false

  defp access(:terminated, _, _), do: {:ok, :terminated}
  defp access(_, state, _) when state in [:deleted, :destroy], do: {:ok, :terminated}
  defp access(:public, :visible, false), do: {:ok, :public}
  defp access(_, nil, _), do: {:error, :resource_unverified}
  defp access(_, _, _), do: {:ok, :unavailable}
end
