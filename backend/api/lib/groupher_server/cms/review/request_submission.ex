defmodule GroupherServer.CMS.Review.RequestSubmission do
  @moduledoc """
  Creates one CMS request per pinned system or community policy scope.

  Business position:

      CMS publish/edit command
        -> immutable content and policy snapshot
          -> scoped ArtimentReview rows
            -> review Effect
  """

  import Ecto.Query

  alias GroupherServer.{AlertWall, CMS, Repo, ReviewBot}
  alias CMS.Articles.MutationLock

  alias CMS.Model.{
    Article,
    ArticleLifecycle,
    ArticleSnapshot,
    ArtimentReview,
    Comment,
    CommentBody,
    CommentLifecycle,
    Community
  }

  alias CMS.Review.{Media, Requests}

  @doc "Creates scoped requests with immutable content and complete configuration snapshots."
  @spec register_in_transaction(map(), map(), map(), :publish | :edit | :recheck | :binding) ::
          {:ok, [ArtimentReview.t()]} | {:error, term()}
  def register_in_transaction(target, content, configs, trigger)
      when is_map(target) and is_map(content) and is_map(configs) and
             trigger in [:publish, :edit, :recheck, :binding] do
    register_in_transaction(target, content, configs, trigger, :all)
  end

  def register_in_transaction(_target, _content, _configs, _trigger) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Creates one request for a specific policy scope inside the caller transaction."
  @spec register_in_transaction(
          map(),
          map(),
          map(),
          :publish | :edit | :recheck | :binding,
          :all | :system | {:community, pos_integer()}
        ) ::
          {:ok, [ArtimentReview.t()]} | {:error, term()}
  def register_in_transaction(target, content, configs, trigger, requested_scope)
      when is_map(target) and is_map(content) and is_map(configs) and
             trigger in [:publish, :edit, :recheck, :binding] and
             (requested_scope == :all or requested_scope == :system or
                (trigger in [:recheck, :binding] and is_tuple(requested_scope) and
                   tuple_size(requested_scope) == 2 and elem(requested_scope, 0) == :community and
                   is_integer(elem(requested_scope, 1)))) do
    CMS.Comments.Summary.for_lifecycle(
      Map.get(target, :lifecycle),
      Map.get(target, :operation_ref),
      fn -> persist_requests(target, content, configs, trigger, requested_scope) end
    )
  end

  def register_in_transaction(_target, _content, _configs, _trigger, _scope) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Freezes the creation review of an initially visible top-level Post comment."
  def freeze_post_comment(
        %Comment{thread: :post, root_comment_id: nil, body: %{version: version, body_hash: hash}},
        %{version: version, body_hash: hash} = evidence,
        configs
      ) do
    with {:ok, scopes} <- review_policy_snapshots(configs, :publish, :all) do
      {:ok,
       %{
         body_version: evidence.version,
         body_hash: evidence.body_hash,
         images: evidence.images,
         scopes: scopes
       }}
    end
  end

  @doc "Validates the frozen creation input before publishing its outbox intent."
  def valid_post_comment_snapshot?(
        %{"body_version" => version, "body_hash" => hash, "images" => images, "scopes" => scopes},
        community_id
      )
      when is_integer(version) and version > 0 and is_binary(hash) and is_list(images) do
    case scopes do
      [%{"community_id" => nil, "policy_snapshot" => %{"scope" => "system"}}] ->
        true

      [
        %{"community_id" => nil, "policy_snapshot" => %{"scope" => "system"}},
        %{"community_id" => ^community_id, "policy_snapshot" => %{"scope" => scope}}
      ] ->
        scope == "community:#{community_id}"

      _ ->
        false
    end
  end

  def valid_post_comment_snapshot?(_, _), do: false

  @doc "Materializes creation requests while the frozen body is still current."
  def materialize_post_comment(article_id, data, operation_ref) do
    %{
      "comment_id" => comment_id,
      "community_id" => community_id,
      "occurred_at" => occurred_at,
      "review" => snapshot
    } = data

    {:ok, submitted_at, 0} = DateTime.from_iso8601(occurred_at)
    expires_at = DateTime.add(submitted_at, 86_400, :second)

    with true <- DateTime.after?(expires_at, DateTime.utc_now(:second)),
         {:ok, :pass} <- MutationLock.lock_comment(comment_id, :exclusive) do
      body = current_post_comment_body(article_id, comment_id, snapshot)

      insert_post_comment_reviews(
        body,
        snapshot,
        comment_id,
        community_id,
        operation_ref,
        expires_at
      )
    else
      false -> {:ok, []}
      {:error, _} = error -> error
    end
  end

  defp current_post_comment_body(article_id, comment_id, snapshot) do
    from(c in Comment,
      join: body in CommentBody,
      on: body.comment_id == c.id,
      join: lifecycle in CommentLifecycle,
      on: lifecycle.comment_id == c.id,
      where:
        c.id == ^comment_id and c.article_id == ^article_id and c.thread == :post and
          is_nil(c.root_comment_id) and lifecycle.state != :deleted and
          body.version == ^snapshot["body_version"] and body.body_hash == ^snapshot["body_hash"],
      select: body.plain_text
    )
    |> Repo.one()
  end

  defp insert_post_comment_reviews(nil, _snapshot, _id, _community, _operation, _expiry) do
    {:ok, []}
  end

  defp insert_post_comment_reviews(body, snapshot, id, community, operation, expiry) do
    community_exists? = Repo.exists?(from(c in Community, where: c.id == ^community))

    rows =
      for scope <- snapshot["scopes"], is_nil(scope["community_id"]) or community_exists? do
        %{
          target_type: :comment,
          comment_id: id,
          community_id: scope["community_id"],
          operation_ref: operation,
          policy_snapshot: scope["policy_snapshot"],
          payload: %{"text" => %{"title" => "", "body" => body}, "images" => snapshot["images"]},
          payload_expires_at: expiry
        }
      end

    CMS.Review.Requests.insert_new_post_comment(rows)
  end

  @doc "在文档发布事务内按选版冻结审核输入，保留每篇的策略、告警动作和初始限制。"
  def register_docs_batch_in_transaction(entries, configs, operation_ref) when is_list(entries) do
    with true <- Repo.in_transaction?(),
         {:ok, operation_ref} <- Ecto.UUID.cast(operation_ref),
         {:ok, ids, scopes, lifecycles} <- doc_scopes(entries, configs, operation_ref),
         {:ok, :pass} <- mark_docs_changed_batch_in_transaction(ids, operation_ref),
         {:ok, requests} <- Requests.insert_docs_batch(scopes) do
      Enum.reduce_while(requests, {:ok, :pass}, fn request, _ ->
        target = %{lifecycle: Map.fetch!(lifecycles, request.article_id)}

        case apply_initial_hold(request, target) do
          {:ok, :pass} -> {:cont, {:ok, :pass}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      {:error, _} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def register_docs_batch_in_transaction(_, _, _) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "撤下文章时失效原审核和所属告警，保留动作历史。"
  def mark_docs_changed_batch_in_transaction(ids, operation_ref) when is_list(ids) do
    with {:ok, operation_ref} <- Ecto.UUID.cast(operation_ref),
         true <- Enum.all?(ids, &(Ecto.UUID.cast(&1) == {:ok, &1})),
         {:ok, :pass} <- Requests.mark_docs_changed_batch_in_transaction(ids) do
      AlertWall.mark_articles_changed_batch_in_transaction(ids, operation_ref)
    else
      {:error, _} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def mark_docs_changed_batch_in_transaction(_, _) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp doc_scopes([], _, _), do: {:ok, [], [], %{}}

  defp doc_scopes(entries, configs, operation_ref) when is_map(configs) do
    ids = for {%{snapshot: %ArticleSnapshot{id: id}}, _, _} <- entries, do: id

    with true <- length(ids) == length(entries),
         {:ok, images} <- Media.article_snapshot_images_batch(ids),
         {:ok, policies} <- doc_policies(entries, configs) do
      Enum.reduce_while(entries, {:ok, [], [], %{}}, fn entry,
                                                        {:ok, articles, rows, lifecycles} ->
        with {%{
                row: %{article: %Article{id: id, thread: :doc}},
                snapshot: %ArticleSnapshot{article_id: id} = snapshot,
                candidate: %{body: body}
              }, %ArticleLifecycle{article_id: id, thread: :doc, state: :published} = lifecycle,
              trigger} <- entry,
             false <- Map.has_key?(lifecycles, id),
             {:ok, %{plain_text: text}} <- CMS.FrontDesk.project(body, [:plain_text]),
             content = %{
               title: snapshot.title || "",
               body: text,
               images: Map.get(images, snapshot.id, [])
             },
             {:ok, attrs} <-
               target_attrs(
                 %{type: :article, article_id: id},
                 content,
                 Map.fetch!(policies, trigger),
                 operation_ref
               ) do
          {:cont,
           {:ok, [id | articles], Enum.reverse(attrs, rows), Map.put(lifecycles, id, lifecycle)}}
        else
          {:error, _} = error -> {:halt, error}
          _ -> {:halt, {:error, CMS.ErrorCat.invalid_review_block()}}
        end
      end)
      |> case do
        {:ok, articles, rows, lifecycles} ->
          {:ok, Enum.reverse(articles), Enum.reverse(rows), lifecycles}

        error ->
          error
      end
    else
      false -> {:error, CMS.ErrorCat.invalid_review_block()}
      {:error, _} = error -> error
    end
  end

  defp doc_scopes(_, _, _), do: {:error, CMS.ErrorCat.invalid_review_block()}

  defp doc_policies(entries, configs) do
    entries
    |> Enum.map(&elem(&1, 2))
    |> Enum.uniq()
    |> Enum.reduce_while({:ok, %{}}, fn trigger, {:ok, policies} ->
      with true <- trigger in [:publish, :edit],
           {:ok, scopes} <- review_policy_snapshots(configs, trigger, :all) do
        {:cont, {:ok, Map.put(policies, trigger, scopes)}}
      else
        false -> {:halt, {:error, CMS.ErrorCat.invalid_review_block()}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp persist_requests(target, content, configs, trigger, requested_scope) do
    with true <- Repo.in_transaction?(),
         {:ok, operation_ref} <- Ecto.UUID.cast(Map.get(target, :operation_ref)),
         {:ok, scopes} <- review_policy_snapshots(configs, trigger, requested_scope),
         {:ok, attrs} <- target_attrs(target, content, scopes, operation_ref),
         {:ok, :pass} <- end_previous_wall_items(target, trigger) do
      insert_scoped_requests(attrs, target)
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp review_policy_snapshots(configs, trigger, scope) do
    case ReviewBot.policy_snapshots(configs, trigger, scope) do
      {:ok, snapshots} -> {:ok, snapshots}
      {:error, _reason} -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp target_attrs(target, content, scopes, operation_ref) do
    with {:ok, payload} <- normalize_content(content),
         {:ok, common} <- validate_target(target) do
      {:ok,
       Enum.map(scopes, fn scope ->
         Map.merge(common, %{
           operation_ref: operation_ref,
           community_id: scope.community_id,
           policy_snapshot: scope.policy_snapshot,
           payload: payload
         })
       end)}
    end
  end

  defp validate_target(%{type: :article, article_id: article_id})
       when is_binary(article_id) do
    {:ok,
     %{
       target_type: :article,
       article_id: article_id
     }}
  end

  defp validate_target(%{type: :comment, comment_id: comment_id})
       when is_integer(comment_id) do
    {:ok,
     %{
       target_type: :comment,
       comment_id: comment_id
     }}
  end

  defp validate_target(_target) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp normalize_content(%{title: title, body: body} = content)
       when is_binary(title) and is_binary(body) do
    {:ok,
     %{"text" => %{"title" => title, "body" => body}, "images" => Map.get(content, :images, [])}}
  end

  defp normalize_content(%{"title" => title, "body" => body} = content)
       when is_binary(title) and is_binary(body) do
    {:ok,
     %{"text" => %{"title" => title, "body" => body}, "images" => Map.get(content, "images", [])}}
  end

  defp normalize_content(_content) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp insert_scoped_requests(scopes, target) do
    opts = Map.take(target, [:new_comment, :defer_wakeup])

    Enum.reduce_while(scopes, {:ok, []}, fn attrs, {:ok, requests} ->
      case CMS.Review.Requests.create_in_transaction(attrs, opts) do
        {:ok, request} ->
          case apply_initial_hold(request, target) do
            {:ok, :pass} -> {:cont, {:ok, [request | requests]}}
            {:error, reason} -> {:halt, {:error, reason}}
          end

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, requests} -> {:ok, Enum.reverse(requests)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_initial_hold(
         %ArtimentReview{policy_snapshot: %{"scope" => "system"}},
         _target
       ) do
    {:ok, :pass}
  end

  defp apply_initial_hold(
         %ArtimentReview{policy_snapshot: %{"review_mode" => "immediate"}},
         _target
       ) do
    {:ok, :pass}
  end

  defp apply_initial_hold(%ArtimentReview{} = request, %{lifecycle: lifecycle}) do
    if CMS.Review.Requests.shared_comment_community_request?(request) do
      {:ok, :pass}
    else
      with {:ok, scope_key} <- restriction_scope(request),
           {:ok, _restriction} <-
             CMS.Review.Restrictions.apply(lifecycle, %{
               scope_key: scope_key,
               type: :ai_review_hold,
               artiment_review_id: request.id,
               operation_ref: request.operation_ref,
               source_ref: "request:#{request.id}:ai_review_hold",
               source: :request,
               applied_at: DateTime.utc_now(:second)
             }) do
        {:ok, :pass}
      else
        {:error, _reason} = error -> error
      end
    end
  end

  defp apply_initial_hold(_request, _target) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp restriction_scope(request), do: {:ok, request_scope(request)}

  defp request_scope(%ArtimentReview{community_id: nil}), do: "platform"
  defp request_scope(%ArtimentReview{community_id: id}), do: "community:#{id}"

  # 新插入的评论尚无旧审核内容或告警；编辑与复审仍走原有失效流程。
  defp end_previous_wall_items(%{type: :comment, new_comment: true}, :publish), do: {:ok, :pass}

  defp end_previous_wall_items(_target, trigger) when trigger in [:recheck, :binding] do
    {:ok, :pass}
  end

  defp end_previous_wall_items(%{type: :article, article_id: id}, _trigger) do
    with {:ok, :pass} <-
           CMS.Review.Requests.mark_content_changed_in_transaction(%{
             type: :article,
             article_id: id
           }) do
      AlertWall.mark_content_changed_in_transaction(:article, id, Ecto.UUID.generate())
    end
  end

  defp end_previous_wall_items(%{type: :comment, comment_id: id}, _trigger) do
    with {:ok, :pass} <-
           CMS.Review.Requests.mark_content_changed_in_transaction(%{
             type: :comment,
             comment_id: id
           }) do
      AlertWall.mark_content_changed_in_transaction(:comment, to_string(id), Ecto.UUID.generate())
    end
  end
end
