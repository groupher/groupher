defmodule GroupherServerWeb.Resolvers.CMS.Interactions do
  @moduledoc """
  Adapts reaction, emotion, report, and private-state fields to CMS Interactions.

      GraphQL interaction field -> this resolver -> CMS.Interactions facade
  """

  alias GroupherServer.Accounts

  alias GroupherServer.Pagi
  alias GroupherServer.CMS
  alias Accounts.Model.User

  @viewer_batch_size 100

  @doc "Records the viewer's upvote on the resolved article and returns the command result."
  def upvote_article(_root, %{article: article} = args, %{context: %{cur_user: user}}) do
    CMS.upvote(article, user, Map.get(args, :command_id))
  end

  @doc "Withdraws the viewer's upvote from the resolved article."
  def undo_upvote_article(_root, %{article: article} = args, %{context: %{cur_user: user}}) do
    CMS.remove_upvote(article, user, Map.get(args, :command_id))
  end

  @doc "Pages the users who upvoted the resolved article."
  def upvoted_users(_root, %{article: article} = args, _info) do
    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      CMS.page_upvoters(article, pagi)
    end
  end

  @doc "Pages the users who collected the resolved article."
  def collected_users(_root, %{article: article} = args, _info) do
    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      CMS.page_article_collectors(article, pagi)
    end
  end

  @doc "Records the viewer's selected emotion on the resolved article."
  def emotion_to_article(_root, %{article: article, emotion: emotion} = args, %{
        context: %{cur_user: user}
      }) do
    CMS.add_reaction(article, emotion, user, Map.get(args, :command_id))
  end

  @doc "Withdraws the viewer's selected emotion from the resolved article."
  def undo_emotion_to_article(_root, %{article: article, emotion: emotion} = args, %{
        context: %{cur_user: user}
      }) do
    CMS.remove_reaction(article, emotion, user, Map.get(args, :command_id))
  end

  @article_preview_fields ~w(latest_upvoted_users latest_collected_users upvote_preview_revision upvote_preview_pending collect_preview_revision collect_preview_pending emotions)a

  @doc "批量读取文章列表选中的点赞预览字段。"
  def article_lite_preview_meta(%{id: id, thread: thread} = article, _args, info) do
    if Absinthe.Resolution.project(info) == [] do
      {:ok, Map.get(article, :meta) || %{}}
    else
      Absinthe.Resolution.Helpers.batch({CMS, :list_article_upvote_previews, thread}, id, fn
        {:ok, rows} -> {:ok, Map.fetch!(rows, id)}
        {:error, _reason} = error -> error
      end)
    end
  end

  @doc "Batch-loads selected member previews on ordinary detail and list reads."
  def article_preview_meta(%{id: id, thread: thread} = article, _args, info) do
    base =
      Map.get(article, :meta) ||
        %{
          thread: thread,
          is_edited: Map.get(article, :is_edited),
          is_comment_locked: Map.get(article, :comments_locked),
          last_active_at: Map.get(article, :last_active_at)
        }

    if Enum.any?(
         Absinthe.Resolution.project(info),
         &(&1.schema_node.identifier in @article_preview_fields)
       ) do
      Absinthe.Resolution.Helpers.batch({CMS, :list_article_preview_meta, thread}, id, fn
        {:ok, rows} -> {:ok, Map.merge(base, Map.fetch!(rows, id))}
        {:error, _reason} = error -> error
      end)
    else
      {:ok, base}
    end
  end

  @doc "Reads a persisted preview and its current pending state under the requested binding."
  def member_preview(_root, %{article: path, type: type} = args, %{context: context}) do
    CMS.reaction_member_preview(
      path,
      args[:comment_inner_id],
      type,
      args[:emotion],
      context[:cur_user]
    )
  end

  @doc "Reads viewer interaction state for up to 100 article paths; anonymous viewers get an empty list."
  def article_interaction_states(_root, %{paths: paths}, info) do
    with {:ok, :pass} <- validate_viewer_batch(paths) do
      case Map.get(info.context, :cur_user) do
        %User{} = user -> CMS.article_interaction_states_for_paths(paths, user)
        _ -> {:ok, []}
      end
    end
  end

  @doc "Formats the parent reaction data using the comment or article emotion definitions."
  def emotions(%{thread: _} = root, _args, _info) do
    {:ok, CMS.format_emotions(root, :comment)}
  end

  def emotions(root, _args, _info) do
    {:ok, CMS.format_emotions(root, :article)}
  end

  defp validate_viewer_batch(paths) when is_list(paths) and length(paths) <= @viewer_batch_size do
    {:ok, :pass}
  end

  defp validate_viewer_batch(_paths) do
    {:error, "viewer batch cannot contain more than 100 paths"}
  end
end
