defmodule GroupherServerWeb.Resolvers.CMS.Comments do
  @moduledoc """
  Adapts Comment queries and mutations to public CMS comment use cases.

      GraphQL Comment field -> this resolver -> CMS.Comments facade
  """

  import ShortMaps

  alias GroupherServer.{Accounts, CMS, FrontDesk, Pagi}
  alias Accounts.Model.User
  alias CMS.Model.Community
  alias GroupherServerWeb.GraphQL.PublicPagination

  @viewer_batch_size 100

  @doc "Locks comments on the resolved article and returns the command result."
  def lock_article_comments(_root, ~m(article command_id)a, %{context: %{cur_user: user}}) do
    CMS.lock_article_comments(article, user, command_id)
  end

  @doc "Unlocks comments on the resolved article and returns the command result."
  def undo_lock_article_comments(_root, ~m(article command_id)a, %{context: %{cur_user: user}}) do
    CMS.unlock_article_comments(article, user, command_id)
  end

  @doc "Reads comment state for the article in its community and thread, with or without a viewer."
  def comments_state(
        _root,
        %{article: article, article_path: %{thread: thread, community: community}},
        %{
          context: %{cur_user: user}
        }
      ) do
    CMS.article_comments_state(thread, article.id, user, community)
  end

  def comments_state(
        _root,
        %{article: article, article_path: %{thread: thread, community: community}},
        _
      ) do
    CMS.article_comments_state(thread, article.id, nil, community)
  end

  @doc "Reads private viewer state for up to 100 comment inner IDs; anonymous viewers get an empty list."
  def comment_viewer_states(
        _root,
        %{article: article_path, comment_inner_ids: comment_inner_ids},
        info
      ) do
    with {:ok, :pass} <- validate_viewer_batch(comment_inner_ids) do
      case Map.get(info.context, :cur_user) do
        %User{} = user -> CMS.comment_viewer_states(article_path, comment_inner_ids, user)
        _ -> {:ok, []}
      end
    end
  end

  @doc "Reads reconciliation state for up to 100 comment inner IDs with the optional viewer."
  def comment_reconcile_states(
        _root,
        %{article: article_path, comment_inner_ids: comment_inner_ids},
        info
      ) do
    with {:ok, :pass} <- validate_viewer_batch(comment_inner_ids),
         viewer <- Map.get(info.context, :cur_user) do
      CMS.reconcile_comment_states(article_path, comment_inner_ids, viewer)
    end
  end

  @doc "Loads the resolved comment with viewer-specific state when a viewer is present."
  def one_comment(_root, %{comment: comment}, %{context: %{cur_user: user}}) do
    CMS.comment_view(comment, user)
  end

  def one_comment(_root, %{comment: comment}, _) do
    CMS.comment_view(comment)
  end

  @doc "读取评论编辑框所需的编号、正文和版本，不组装互动状态。"
  def comment_body(_root, %{comment: path}, info) do
    alias GroupherServerWeb.GraphQL.PublicAdmission
    view = if PublicAdmission.public_read?(info), do: :published_body, else: :body
    FrontDesk.comment(path, PublicAdmission.viewer(info), view: view)
  end

  @doc "Resolves the canonical CommentPage with an independent PagiInput."
  def comment_page(
        _root,
        %{
          article: article,
          article_path: %{community: community, thread: thread}
        } = args,
        info
      ) do
    filter = Map.get(args, :filter) || %{}
    mode = Map.get(args, :mode, :replies)

    with {:ok, pagi} <- PublicPagination.resolve(info, args[:pagi], community) do
      CMS.page_comments(
        thread,
        article.id,
        community,
        filter,
        pagi,
        mode,
        GroupherServerWeb.GraphQL.PublicAdmission.viewer(info)
      )
    end
  end

  @doc "Pages participants in the article's comments within its community and thread."
  def paged_comments_participants(
        _root,
        %{article: article, article_path: %{thread: thread, community: community}} = args,
        _info
      ) do
    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      CMS.page_comment_participants(thread, article.id, pagi, community)
    end
  end

  @doc "Creates a comment from the trusted body and its resolved article path."
  def create_comment(
        _root,
        %{
          article: %CMS.Model.Article{} = post,
          article_path: %{thread: :post},
          body_bag: body_bag,
          command_id: command_id
        },
        %{context: %{cur_user: user}}
      )
      when is_struct(post.community, Community) do
    CMS.create_published_post_comment(post, body_bag, user, command_id)
  end

  def create_comment(
        _root,
        %{
          article: article,
          article_path: %{community: community_slug, thread: thread},
          body_bag: body_bag
        } = args,
        %{context: %{cur_user: user}}
      ) do
    with {:ok, %Community{} = community} <-
           GroupherServer.CMS.resolve_community_ref(community_slug) do
      article = article |> Map.delete(:__struct__) |> Map.put(:community, community)

      CMS.create_contributing_comment(
        thread,
        article,
        body_bag,
        user,
        Map.get(args, :command_id)
      )
    end
  end

  @doc "Updates the comment body against its expected version in the request's community."
  def update_comment(_root, ~m(body_bag comment expected_version)a = args, %{
        context: %{cur_user: user}
      }) do
    CMS.update_comment(
      comment,
      body_bag,
      expected_version,
      user,
      Map.get(args, :command_id),
      get_in(args, [:comment_path, :article, :community]),
      Map.get(args, :annotation_notes, []),
      Map.get(args, :item_edits, [])
    )
  end

  @doc "Deletes the resolved comment for the viewer in the community from the comment path."
  def delete_comment(_root, ~m(comment)a = args, %{context: %{cur_user: user}}) do
    CMS.delete_comment(
      comment,
      user,
      Map.get(args, :command_id),
      get_in(args, [:comment_path, :article, :community])
    )
  end

  @doc "Restores the resolved comment for the viewer in the community from the comment path."
  def restore_comment(_root, ~m(comment)a = args, %{context: %{cur_user: user}}) do
    CMS.restore_comment(
      comment,
      user,
      Map.get(args, :command_id),
      get_in(args, [:comment_path, :article, :community])
    )
  end

  @doc "Creates a reply to the resolved comment using the body bag and the article's community."
  def reply_comment(_root, %{comment: comment, body_bag: body_bag} = args, %{
        context: %{cur_user: user}
      }) do
    community_slug = get_in(args, [:comment_path, :article, :community])

    CMS.reply_with_contribution(
      comment,
      body_bag,
      user,
      Map.get(args, :command_id),
      community_slug
    )
  end

  @doc "Records the viewer's upvote on the resolved comment and returns the command result."
  def upvote_comment(_root, %{comment: comment} = args, %{context: %{cur_user: user}}) do
    CMS.upvote(comment, user, Map.get(args, :command_id))
  end

  @doc "Withdraws the viewer's upvote from the resolved comment."
  def undo_upvote_comment(_root, %{comment: comment} = args, %{context: %{cur_user: user}}) do
    CMS.remove_upvote(comment, user, Map.get(args, :command_id))
  end

  @doc "Records the viewer's selected emotion on the resolved comment."
  def emotion_to_comment(_root, %{comment: comment, emotion: emotion} = args, %{
        context: %{cur_user: user}
      }) do
    CMS.add_reaction(comment, emotion, user, Map.get(args, :command_id))
  end

  @doc "Withdraws the viewer's selected emotion from the resolved comment."
  def undo_emotion_to_comment(_root, %{comment: comment, emotion: emotion} = args, %{
        context: %{cur_user: user}
      }) do
    CMS.remove_reaction(comment, emotion, user, Map.get(args, :command_id))
  end

  @doc "Marks the resolved comment as the solution on behalf of the signed-in user."
  def accept_solution(_root, %{comment: comment} = args, %{context: %{cur_user: user}}) do
    CMS.accept_comment_solution(comment, user, Map.get(args, :command_id))
  end

  @doc "Revokes the solution designation for the resolved comment."
  def revoke_solution(_root, %{comment: comment} = args, %{context: %{cur_user: user}}) do
    CMS.revoke_comment_solution(comment, user, Map.get(args, :command_id))
  end

  @doc "Pins the resolved comment on behalf of the signed-in user."
  def pin_comment(_root, ~m(comment)a = args, %{context: %{cur_user: user}}) do
    CMS.pin_comment(comment, user, Map.get(args, :command_id))
  end

  @doc "Removes the pin from the resolved comment on behalf of the signed-in user."
  def undo_pin_comment(_root, ~m(comment)a = args, %{context: %{cur_user: user}}) do
    CMS.unpin_comment(comment, user, Map.get(args, :command_id))
  end

  @doc "Returns the parent comment's article-local ID, or nil when it is absent."
  def comment_inner_id(%{inner_id: inner_id}, _args, _info) when not is_nil(inner_id) do
    {:ok, inner_id}
  end

  def comment_inner_id(_comment, _args, _info) do
    {:ok, nil}
  end

  @doc "Resolves an independent reply collection; FrontDesk supplies the canonical comment."
  def comment_reply_page(
        _root,
        %{comment: comment, comment_path: %{article: %{community: community}}} = args,
        info
      ) do
    with {:ok, pagi} <- PublicPagination.resolve(info, args[:pagi], community) do
      CMS.page_comment_replies(
        comment,
        community,
        Map.get(args, :filter) || %{},
        pagi,
        GroupherServerWeb.GraphQL.PublicAdmission.viewer(info)
      )
    end
  end

  defp validate_viewer_batch(paths) when is_list(paths) and length(paths) <= @viewer_batch_size do
    {:ok, :pass}
  end

  defp validate_viewer_batch(_paths) do
    {:error, "viewer batch cannot contain more than 100 paths"}
  end
end
