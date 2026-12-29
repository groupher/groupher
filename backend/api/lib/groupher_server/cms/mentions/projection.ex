defmodule GroupherServer.CMS.Mentions.Projection do
  @moduledoc """
  只使用正文命令提供的选版和原绑定。保留候选顺序，不重新查询正文或推断公开事实。

      已选正文 -> FrontDesk.project -> 有序引用候选
  """

  alias GroupherServer.CMS
  alias CMS.FrontDesk

  alias CMS.Model.{
    ArticleBinding,
    ArticleBody,
    ArticlePublic,
    ArticleSnapshot,
    Comment,
    CommentBody
  }

  def article(
        %ArticlePublic{article_id: article_id, snapshot_id: snapshot_id} = public,
        %ArticleSnapshot{
          id: snapshot_id,
          article_id: article_id,
          body_id: body_id,
          body: %ArticleBody{id: body_id, article_id: article_id, type: :snapshot} = body
        },
        %{
          binding: %ArticleBinding{article_id: article_id, thread: thread} = binding,
          instance_id: instance
        },
        operation_ref
      )
      when thread in [:post, :blog, :changelog, :doc, :ticket] and is_binary(article_id) and
             is_binary(snapshot_id) and is_binary(body_id) and
             is_struct(public.published_at, DateTime) and is_struct(public.updated_at, DateTime) do
    selection = %{
      source: %{type: thread, article_id: article_id},
      selection_key: {thread, article_id, scope(binding, instance), snapshot_id},
      revision: %{snapshot_id: snapshot_id, published_at: public.published_at},
      # Doc 发布与订阅共用封存时间，公开行的写入可能跨秒。
      mentioned_at: if(thread == :doc, do: public.published_at, else: public.updated_at)
    }

    project(body, selection, binding, operation_ref)
  end

  def article(_, _, _, _), do: {:error, :invalid_mention_selection}

  def comment(
        %Comment{article_id: article_id, thread: thread, body: %CommentBody{} = body} = comment,
        %{binding: %ArticleBinding{article_id: article_id, thread: thread}} = scope,
        operation_ref
      ) do
    with {:ok, fields} <- FrontDesk.project(body, [:version, :body_hash, :written_references]) do
      comment(comment, scope, operation_ref, fields)
    end
  end

  def comment(_, _, _), do: {:error, :invalid_mention_selection}

  def comment(
        %Comment{
          id: id,
          article_id: article_id,
          thread: thread,
          body: %CommentBody{
            comment_id: id,
            updated_at: updated_at,
            version: version,
            body_hash: hash,
            project_selection: :full
          }
        },
        %{
          binding: %ArticleBinding{article_id: article_id, thread: thread} = binding,
          instance_id: instance
        },
        operation_ref,
        %{version: version, body_hash: hash, written_references: written}
      )
      when thread in [:post, :blog, :changelog, :doc] and is_integer(id) and id > 0 and
             is_binary(article_id) and is_struct(updated_at, DateTime) do
    if is_integer(version) and version > 0 and is_binary(hash) and hash != "" and
         is_list(written) do
      selection = %{
        source: %{type: :comment, comment_id: id, parent: %{type: thread, article_id: article_id}},
        selection_key: {:comment, id, scope(binding, instance), version},
        revision: %{version: version, body_hash: hash},
        mentioned_at: updated_at
      }

      attach_context(written, selection, binding, operation_ref)
    else
      {:error, :invalid_mention_selection}
    end
  end

  def comment(_, _, _, _), do: {:error, :invalid_mention_selection}

  defp scope(binding, instance) do
    %{binding_id: binding.id, community_id: binding.community_id, instance_id: instance}
  end

  defp project(body, selection, binding, operation_ref) do
    with {:ok, %{written_references: written}} <- FrontDesk.project(body, [:written_references]) do
      attach_context(written, selection, binding, operation_ref)
    end
  end

  defp attach_context(written, selection, binding, operation_ref)
       when is_integer(binding.id) and binding.id > 0 and is_integer(binding.community_id) and
              binding.community_id > 0 and is_binary(operation_ref) and operation_ref != "" do
    {_, _, scope, _} = selection.selection_key

    if is_integer(scope.instance_id) and scope.instance_id > 0 do
      {:ok,
       Map.merge(selection, %{
         binding_id: binding.id,
         binding_ref: scope.instance_id,
         community_id: binding.community_id,
         operation_ref: operation_ref,
         written_references: written
       })}
    else
      {:error, :unconfirmed_mention_scope}
    end
  end

  defp attach_context(_, _, _, _), do: {:error, :invalid_mention_selection}
end
