defmodule GroupherServer.CMS.Comments.Commands.Create do
  @moduledoc """
  Creates top-level Comments and replies through `receipt_pipeline` entries.

  Business position:

      Client
        -> GraphQL
        -> CMS.Comments
        -> Comments.Commands.Create create/reply
        -> runner transaction + CMS.Gate.check_*_in_transaction
        -> canonical aggregate transaction + durable Comment effects
        -> commit
        -> best-effort mention / notification jobs
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  require GroupherServer.CMS.Comments.ErrorCat

  alias GroupherServer.{Accounts, Analysis, CMS, ReviewBot}
  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias Accounts.Model.User
  alias CMS.{Comments.ErrorCat, FrontDesk}
  alias CMS.Comments.Commands.CommentConfirmation, as: Confirmation
  alias CMS.Articles.Query, as: ArticleQuery
  alias CMS.Comments.{Effects, Mentions, Persist, Query, Summary}
  alias CMS.Gate.ErrorCat, as: GateErrorCat
  alias CMS.Gate.Context.Access.PostComment
  alias CMS.ErrorCat, as: CmsErrorCat

  alias CMS.Comments.{
    Lifecycle,
    Replies
  }

  alias CMS.Model.{
    Comment,
    Community,
    Article
  }

  alias Helper.T

  @pipeline operation: :comment_create,
            confirmation: Confirmation,
            target: :command_target,
            params: :command_params
  receipt_pipeline run_create(
                     thread,
                     article,
                     body,
                     user,
                     command_id,
                     community,
                     info,
                     command_target,
                     record_contribution?,
                     submission,
                     command_params
                   ) do
    gate(fn _target -> authorize_create(thread, article, user, community, info) end)

    change(fn context, operation_ref ->
      with {:ok, result} <-
             create_new(
               thread,
               context,
               body,
               user,
               command_id,
               operation_ref,
               record_contribution?
             ),
           {:ok, _} <-
             CMS.Widgets.Submissions.record_comment(
               submission,
               community,
               result.comment,
               command_id,
               user
             ),
           {:ok, _contribution} <-
             record_inline_contribution(result, user, record_contribution? and thread != :post) do
        {:ok, result}
      end
    end)

    confirm(fn result -> created_confirmation(result, article) end)

    present(fn confirmation ->
      created_result(confirmation, article, command_id, community, user)
    end)
  end

  @pipeline operation: :comment_reply,
            confirmation: Confirmation,
            target: :target_comment,
            params: :command_params
  receipt_pipeline run_reply(
                     target_comment,
                     body,
                     user,
                     command_id,
                     community,
                     record_contribution?,
                     submission,
                     command_params
                   ) do
    gate(fn _target ->
      with {:ok, {canonical, article}} <-
             CMS.Gate.check_comment_in_transaction(
               user,
               :reply_comment,
               target_comment,
               community
             ) do
        {:ok, %{comment: canonical, article: article}}
      end
    end)

    change(fn %{comment: canonical, article: article}, operation_ref ->
      with {:ok, result} <-
             reply_new_from_canonical(canonical, article, body, user, command_id, operation_ref),
           {:ok, _} <-
             CMS.Widgets.Submissions.record_comment(
               submission,
               community,
               result.comment,
               command_id,
               user
             ),
           {:ok, _contribution} <- record_inline_contribution(result, user, record_contribution?) do
        {:ok, result}
      end
    end)

    confirm(fn result ->
      {:ok,
       %Confirmation{
         data: %{
           "comment_id" => to_string(result.comment.id),
           "article_id" => result.article.id,
           "command_id" => command_id
         }
       }}
    end)

    present(fn confirmation -> reply_result(confirmation, target_comment, community, user) end)
  end

  @doc "Executes the top-level Comment `receipt_pipeline`."
  @spec execute(T.thread(), map(), String.t(), User.t(), String.t() | nil) :: T.domain_res(map())
  def execute(thread, article, body, %User{} = user, command_id) when is_map(article) do
    create(thread, article, body, user, command_id)
  end

  @doc """
  Creates a top-level Comment from an already resolved Article identity.

  The Article is reloaded canonically inside the aggregate transaction before
  authorization or writes occur.

  ## Examples

      CMS.Comments.Commands.Create.create(:post, post, body, actor)
  """
  @spec create(T.thread(), T.article(), String.t(), User.t(), String.t() | nil) ::
          T.domain_res(map())
  def create(thread, article, body, user, command_id, record_contribution? \\ false)

  def create(thread, %Article{} = article, body, %User{} = user, command_id, record_contribution?) do
    with {:ok, info} <- CMS.Artiment.Matcher.match_interaction(article) do
      community =
        case Map.get(article, :community) do
          %Community{} = community -> community
          _ -> nil
        end

      do_create(
        thread,
        article,
        body,
        user,
        info,
        command_id,
        community,
        record_contribution? and thread != :post
      )
    end
  end

  def create(:post, projection, body, %User{} = user, command_id, _record_contribution?)
      when is_map(projection) do
    with {:ok, article_id} <- projection_article_id(projection) do
      article = %Article{id: article_id, thread: :post}

      with {:ok, info} <- CMS.Artiment.Matcher.match_interaction(article) do
        do_create(:post, article, body, user, info, command_id, Map.get(projection, :community))
      end
    end
  end

  def create(thread, projection, body, %User{} = user, command_id, record_contribution?)
      when is_map(projection) do
    with {:ok, article_id} <- projection_article_id(projection),
         {:ok, %Article{thread: ^thread} = article} <-
           FrontDesk.article(article_id, mode: :internal),
         {:ok, info} <- CMS.Artiment.Matcher.match_interaction(article) do
      do_create(
        thread,
        article,
        body,
        user,
        info,
        command_id,
        Map.get(projection, :community),
        record_contribution?
      )
    else
      {:error, _reason} = error -> error
    end
  end

  @doc "Creates a Post comment from the authenticated publishing entry point."
  def published_post(
        %Article{thread: :post, community: %Community{} = community} = post,
        body,
        %User{} = user,
        command_id
      ) do
    do_create(:post, post, body, user, nil, command_id, community, true)
  end

  @doc "Posts a Widget comment with its source in the receipt transaction."
  def widget_comment(
        %Article{thread: :post, community: %Community{} = community} = article,
        body,
        %User{} = user,
        command_id,
        submission
      )
      when is_map(submission) do
    do_create(:post, article, body, user, nil, command_id, community, true, submission)
  end

  defp submission_intent(body, nil), do: body

  defp submission_intent(body, submission) do
    %{
      body: CMS.Widgets.Submissions.body_intent(body),
      widget_submission: Map.delete(submission, :environment)
    }
  end

  defp projection_article_id(%{id: article_id}) when is_binary(article_id) do
    {:ok, article_id}
  end

  defp projection_article_id(%{article_id: article_id}) when is_binary(article_id) do
    {:ok, article_id}
  end

  defp projection_article_id(_projection), do: {:error, CmsErrorCat.custom("article not found")}

  defp do_create(
         thread,
         article,
         body,
         %User{} = user,
         info,
         command_id,
         community,
         record_contribution? \\ false,
         submission \\ nil
       ) do
    if is_nil(command_id) do
      {:error, CmsErrorCat.command_id_required()}
    else
      run_create(
        thread,
        article,
        body,
        user,
        command_id,
        community,
        info,
        {:comment, article.id},
        record_contribution?,
        submission,
        submission_intent(body, submission)
      )
      |> normalize_comments_locked()
    end
  end

  defp record_inline_contribution(%{comment: %Comment{inserted_at: occurred_at}}, user, true) do
    Analysis.record_comment_in_transaction(user.id, DateTime.to_date(occurred_at))
  end

  defp record_inline_contribution(_result, _user, false), do: {:ok, :skipped}

  defp created_confirmation(
         %{comment: %Comment{id: comment_id}, command_id: command_id},
         %Article{id: article_id}
       ) do
    {:ok,
     %Confirmation{
       data: %{
         "comment_id" => to_string(comment_id),
         "article_id" => article_id,
         "command_id" => command_id
       }
     }}
  end

  defp created_confirmation(_result, _article) do
    {:error, CmsErrorCat.command_result_unavailable()}
  end

  defp authorize_create(
         :post,
         %Article{id: id, thread: :post},
         user,
         %Community{} = community,
         _info
       ) do
    with {:ok, _} <- CMS.Comments.ResourceSubscription.prepare(id, community.id) do
      CMS.Gate.post_comment(user, id, community)
    end
  end

  defp authorize_create(_thread, article, user, community, info) do
    case community do
      %Community{} = community ->
        with {:ok, canonical} <-
               CMS.Gate.check_in_transaction(user, :create_comment, article, community) do
          {:ok, %{article: canonical, community: community, info: info}}
        end

      _ ->
        {:error, ArticleErrorCat.binding_context_required()}
    end
  end

  defp create_new(
         thread,
         %{article: article, community: community} = context,
         body,
         user,
         command_id,
         operation_ref,
         record_contribution?
       ) do
    with {:ok, policy} <- ReviewBot.configs_for_target(community.id, :comment),
         {:ok, comment} <- insert_head_record(context, thread, body, user),
         {:ok, prepared} <- Mentions.created(comment, article, operation_ref, community.id) do
      finish_creation(thread, article, comment, user, community, %{
        command_id: command_id,
        operation_ref: operation_ref,
        policy: policy,
        prepared: prepared,
        record_contribution?: record_contribution?,
        binding: Map.get(context, :binding)
      })
    end
  end

  defp finish_creation(:post, article, comment, user, community, context) do
    op = context.operation_ref

    with {:ok, lifecycle} <- Lifecycle.ensure_created(comment.id),
         {:ok, review} <-
           CMS.Review.RequestSubmission.freeze_post_comment(
             comment,
             context.prepared.review,
             context.policy
           ),
         {:ok, {result, summary}} <-
           Summary.with_post_creation(article, comment, user, op, fn ->
             complete_create_new(:post, article, comment, community, context, lifecycle)
           end),
         {:ok, _event} <-
           Effects.post_created(
             result.comment,
             context.binding,
             op,
             review,
             summary,
             result.notice,
             context.record_contribution?
           ) do
      {:ok, result}
    end
  end

  defp finish_creation(thread, article, comment, _user, community, context) do
    Summary.with_creation(article, comment, context.operation_ref, fn ->
      finish_create_new(thread, article, comment, community, context)
    end)
  end

  defp finish_create_new(thread, article, comment, community, context) do
    with {:ok, lifecycle} <- Lifecycle.ensure_created(comment.id),
         {:ok, _} <-
           register_comment_review(
             comment,
             lifecycle,
             context.prepared.review,
             context.operation_ref,
             context.policy
           ) do
      complete_create_new(thread, article, comment, community, context, lifecycle)
    end
  end

  defp complete_create_new(thread, article, comment, community, context, lifecycle) do
    %{command_id: command_id, operation_ref: operation_ref} = context
    capture_mode = if thread == :post, do: :deferred, else: :direct

    with {:ok, _active_article} <- update_active_timestamp(thread, article, comment),
         {:ok, _} <-
           record_created_metric(thread, article, community, comment, operation_ref),
         {:ok, captured} <-
           CMS.Mentions.capture_in_transaction(context.prepared.selection, capture_mode),
         {:ok, _} <-
           CMS.Comments.NoticeFact.register_in_transaction(
             comment,
             context.prepared.selection,
             operation_ref,
             :comment
           ),
         {:ok, _} <-
           CMS.SearchArtiments.SourceJoint.comment(article, comment, operation_ref, :create) do
      {:ok,
       %{
         comment: comment,
         comment_lifecycle: lifecycle,
         notice: if(CMS.Comments.NoticeFact.enabled?(comment), do: nil, else: captured.notice),
         article: article,
         community: community,
         command_id: command_id
       }}
    end
  end

  defp created_result(
         %Confirmation{data: %{"comment_id" => result_key}},
         %Article{id: article_id, thread: :post},
         command_id,
         %Community{} = community,
         user
       ) do
    with {comment_id, ""} when comment_id > 0 <- Integer.parse(result_key),
         {:ok, {comment, canonical_article}} <-
           FrontDesk.post_comment_result(article_id, community, comment_id, user) do
      {:ok, comment_result(comment, canonical_article, command_id, canonical_article.community)}
    else
      _ -> {:error, CmsErrorCat.command_result_unavailable()}
    end
  end

  defp created_result(receipt, article, command_id, community, user) do
    replay_created(receipt, article, command_id, community, user)
  end

  defp replay_created(receipt, article, command_id, request_community, user) do
    with {:ok, comment} <- confirmed_comment(receipt),
         {:ok, %Community{} = community} <- replay_community(comment, request_community),
         {:ok, canonical_article} <- replay_article(article, community, user) do
      {:ok, comment_result(comment, canonical_article, command_id, community)}
    else
      _ -> {:error, CmsErrorCat.command_result_unavailable()}
    end
  end

  defp confirmed_comment(%Confirmation{data: %{"comment_id" => result_key}})
       when is_binary(result_key) do
    case Integer.parse(result_key) do
      {result_id, ""} -> FrontDesk.comment(result_id, mode: :internal)
      _ -> {:error, CmsErrorCat.command_result_unavailable()}
    end
  end

  defp confirmed_comment(_receipt) do
    {:error, CmsErrorCat.command_result_unavailable()}
  end

  defp comment_result(comment, article, command_id, community) do
    %{
      comment:
        comment
        |> Query.comment_with_reply_author()
        |> Map.put(:request_community_slug, community.slug),
      article: article,
      community: community,
      command_id: command_id
    }
  end

  defp replay_community(_comment, %Community{} = community), do: {:ok, community}

  defp replay_community(comment, _request_community) do
    CMS.Comments.RequestCommunity.resolve(comment)
  end

  defp replay_article(%Article{id: article_id, thread: thread}, %Community{} = community, user) do
    with {:ok, binding} <- FrontDesk.resolve_binding(article_id, community.id) do
      FrontDesk.article(
        %{
          community: community.slug,
          thread: thread,
          inner_id: binding.inner_id
        },
        user
      )
    end
  end

  defp replay_article(article, _community, _user), do: replay_article(article)

  defp replay_article(%Article{id: article_id}) do
    FrontDesk.article(article_id, mode: :internal, preload: [author: :user])
  end

  defp replay_article(%{id: article_id}) when is_binary(article_id) do
    {:error, CmsErrorCat.command_result_unavailable()}
  end

  @doc """
  Creates a reply after reloading and authorizing its target Comment inside the
  parent Article aggregate transaction.

  ## Examples

      CMS.Comments.Commands.Create.reply(parent_comment, body, actor)
  """
  @spec reply(Comment.t() | T.id(), String.t(), User.t()) :: T.domain_res(map())
  def reply(comment_or_id, body, %User{} = user), do: reply(comment_or_id, body, user, nil)

  @doc "Creates a reply using an optional command id."
  @spec reply(Comment.t() | T.id(), String.t(), User.t(), String.t() | nil) :: T.domain_res(map())
  def reply(%Comment{} = target_comment, body, %User{} = user, command_id) do
    with {:ok, %Community{} = community} <-
           CMS.Comments.RequestCommunity.resolve(target_comment) do
      reply(target_comment, body, user, command_id, community)
    end
  end

  def reply(comment_id, body, %User{} = user, command_id) do
    with {:ok, target_comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      reply(target_comment, body, user, command_id)
    end
  end

  def reply(
        %Comment{} = target_comment,
        body,
        %User{} = user,
        command_id,
        %Community{} = community,
        record_contribution? \\ false,
        submission \\ nil
      ) do
    if is_nil(command_id) do
      {:error, CmsErrorCat.command_id_required()}
    else
      run_reply(
        target_comment,
        body,
        user,
        command_id,
        community,
        record_contribution?,
        submission,
        submission_intent(body, submission)
      )
      |> normalize_comments_locked()
    end
  end

  defp reply_result(%Confirmation{data: data}, target_comment, community, user) do
    with {:ok, binding} <- FrontDesk.resolve_binding(target_comment.article_id, community.id),
         {:ok, thread} <- FrontDesk.thread_of(target_comment),
         {:ok, article} <-
           FrontDesk.article(
             %{
               community: community.slug,
               thread: thread,
               inner_id: binding.inner_id
             },
             user
           ) do
      replay_created(
        %Confirmation{data: data},
        article,
        data["command_id"],
        community,
        user
      )
    end
  end

  defp reply_new_from_canonical(
         canonical,
         article,
         body,
         %User{} = user,
         command_id,
         operation_ref
       ) do
    with replying_comment <- Query.comment_with_reply_author(canonical),
         {:ok, thread} <- FrontDesk.thread_of(replying_comment),
         %Community{} = community <- Map.get(article, :community),
         article <- ArticleQuery.article_with_author(article),
         {:ok, info} <- CMS.Artiment.Matcher.match_interaction(article) do
      reply_new(
        replying_comment,
        body,
        user,
        thread,
        info,
        article,
        community,
        command_id,
        operation_ref
      )
    end
  end

  defp reply_new(
         replying_comment,
         body,
         %User{} = user,
         thread,
         info,
         article,
         community,
         command_id,
         operation_ref
       ) do
    with {:ok, replied_comment} <-
           Persist.insert_comment(
             body,
             thread,
             info.foreign_key,
             article,
             community,
             user,
             replying_comment
           ) do
      Summary.with_creation(article, replied_comment, operation_ref, fn ->
        finish_reply_new(
          replying_comment,
          replied_comment,
          user,
          thread,
          article,
          community,
          command_id,
          operation_ref
        )
      end)
    end
  end

  defp finish_reply_new(
         replying_comment,
         replied_comment,
         user,
         thread,
         article,
         community,
         command_id,
         operation_ref
       ) do
    parent_comment = Replies.root_comment(replying_comment)

    with {:ok, lifecycle} <- Lifecycle.ensure_created(replied_comment.id),
         {:ok, policy} <- ReviewBot.configs_for_target(community.id, :comment),
         {:ok, prepared} <-
           Mentions.created(replied_comment, article, operation_ref, community.id),
         {:ok, _review} <-
           register_comment_review(
             replied_comment,
             lifecycle,
             prepared.review,
             operation_ref,
             policy
           ),
         {:ok, _reply_binding} <- Persist.insert_reply_binding(replied_comment, replying_comment),
         {:ok, reply_with_meta} <-
           Persist.update_reply_to_others_state(parent_comment, replying_comment, replied_comment),
         {:ok, associated_reply} <-
           Persist.associate_reply(reply_with_meta, replying_comment),
         {:ok, _activity_time} <- update_active_timestamp(thread, article, associated_reply),
         {:ok, _} <-
           record_comment_metric(article, community, replied_comment, operation_ref),
         mode = CMS.Comments.NoticeFact.capture_mode(associated_reply, :direct),
         {:ok, _} <- CMS.Mentions.capture_in_transaction(prepared.selection, mode),
         {:ok, _} <-
           CMS.Comments.NoticeFact.register_in_transaction(
             associated_reply,
             prepared.selection,
             operation_ref,
             :comment
           ),
         {:ok, _} <- Effects.replied(associated_reply, user, community, operation_ref) do
      {:ok,
       %{
         comment: associated_reply,
         article: article,
         community: community,
         command_id: command_id
       }}
    end
  end

  defp insert_head_record(%PostComment{} = admitted, :post, body, user) do
    case Persist.insert_post_comment(
           body,
           admitted.article,
           admitted.binding,
           admitted.question?,
           user
         ) do
      {:ok, comment} -> {:ok, comment}
      {:error, details} -> create_comment(details)
    end
  end

  defp insert_head_record(
         %{article: article, info: info, community: community},
         thread,
         body,
         user
       ) do
    create_comment_record(body, thread, info.foreign_key, article, community, user)
  end

  defp create_comment_record(body, thread, foreign_key, article, community, user) do
    case Persist.insert_comment(body, thread, foreign_key, article, community, user) do
      {:ok, comment} -> {:ok, comment}
      {:error, details} -> create_comment(details)
    end
  end

  defp register_comment_review(%Comment{} = comment, lifecycle, evidence, operation_ref, configs) do
    content = %{title: "", body: evidence.plain_text, images: evidence.images}

    target = %{
      type: :comment,
      new_comment: true,
      comment_id: comment.id,
      lifecycle: lifecycle,
      operation_ref: operation_ref
    }

    CMS.Review.RequestSubmission.register_in_transaction(target, content, configs, :publish)
  end

  defp update_active_timestamp(_thread, _article, %Comment{is_article_author: true}) do
    {:ok, :pass}
  end

  defp update_active_timestamp(thread, article, %Comment{}) do
    CMS.Articles.update_active_timestamp(thread, article)
  end

  defp record_created_metric(:post, _article, _community, _comment, _ref), do: {:ok, :pass}

  defp record_created_metric(_thread, article, community, comment, ref) do
    record_comment_metric(article, community, comment, ref)
  end

  defp record_comment_metric(article, community, comment, operation_ref) do
    Analysis.metric_event_append_article_action(
      article,
      operation_ref,
      :comment_created,
      community_id: community.id,
      user_id: comment.author_id,
      fact_id: comment.id,
      occurred_at: comment.inserted_at
    )
  end

  defp article_comments_locked(details) do
    {:error, GateErrorCat.article_comments_locked(details)}
  end

  defp normalize_comments_locked(
         {:error, ErrorCat.error_pattern(reason: :article_comments_locked)}
       ) do
    article_comments_locked("this article is forbid comment")
  end

  defp normalize_comments_locked(result), do: result

  defp create_comment(details), do: {:error, ErrorCat.create_comment(details)}
end
