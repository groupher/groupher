defmodule GroupherServer.CMS.Review.Requests do
  @moduledoc """
  Owns the current CMS review request for each resource scope.

      locked resource command -> replace old request -> insert fixed request
      -> worker result -> apply only while the request is current
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo, ReviewBot}
  alias CMS.Review.Effects
  alias CMS.Model.{ArtimentReview, Comment}

  @doc "Identifies a Community review request for a Comment shared across Communities."
  def shared_comment_community_request?(%ArtimentReview{
        target_type: :comment,
        community_id: community_id,
        comment_id: comment_id
      })
      when is_integer(community_id) do
    case Repo.get(Comment, comment_id) do
      %Comment{thread: thread} when thread in [:post, :blog, :changelog, :doc] -> true
      _ -> false
    end
  end

  def shared_comment_community_request?(_request), do: false

  @doc "Creates the current request inside the resource command's transaction."
  @spec create_in_transaction(map(), map()) :: {:ok, ArtimentReview.t()} | {:error, term()}
  def create_in_transaction(attrs, opts \\ %{})

  def create_in_transaction(attrs, opts) when is_map(attrs) and is_map(opts) do
    with true <- Repo.in_transaction?(),
         {:ok, attrs} <- validate_attrs(attrs),
         {:ok, :pass} <- supersede_current(attrs, opts),
         {:ok, request} <- insert_request(attrs),
         {:ok, _event} <-
           register_effect(request, opts) do
      {:ok, request}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def create_in_transaction(_attrs, _opts), do: {:error, CMS.ErrorCat.invalid_review_block()}

  defp register_effect(request, %{directed: true} = opts) do
    if Map.get(opts, :defer_wakeup, false) do
      {:error, :handoff_unverified}
    else
      Effects.handoff(request)
    end
  end

  defp register_effect(request, opts) do
    CMS.Review.Source.register(request, Map.get(opts, :defer_wakeup, false))
  end

  @doc "Inserts a newly created Post Comment's frozen system and community requests in one statement."
  def insert_new_post_comment(scopes) do
    now = DateTime.utc_now(:second)

    rows =
      Enum.reduce_while(scopes, {:ok, []}, fn attrs, {:ok, rows} ->
        case validate_attrs(attrs) do
          {:ok, row} ->
            {:cont, {:ok, [Map.merge(row, %{inserted_at: now, updated_at: now}) | rows]}}

          {:error, _reason} = error ->
            {:halt, error}
        end
      end)

    with {:ok, rows} <- rows do
      {_count, requests} =
        Repo.insert_all(ArtimentReview, Enum.reverse(rows),
          on_conflict: :nothing,
          returning: true
        )

      {:ok, requests}
    end
  end

  @doc "整批失效后创建新的 Docs 审核请求，逐项验证策略和请求身份。"
  def insert_docs_batch([]), do: {:ok, []}

  def insert_docs_batch(scopes) when is_list(scopes) do
    now = DateTime.utc_now(:second)

    rows =
      Enum.reduce_while(scopes, {:ok, []}, fn attrs, {:ok, acc} ->
        case validate_attrs(attrs) do
          {:ok, row} ->
            {:cont, {:ok, [Map.merge(row, %{inserted_at: now, updated_at: now}) | acc]}}

          {:error, _} = error ->
            {:halt, error}
        end
      end)

    with true <- Repo.in_transaction?(),
         {:ok, rows} <- rows,
         ordered = Enum.reverse(rows),
         {count, requests} <- Repo.insert_all(ArtimentReview, ordered, returning: true),
         true <- count == length(ordered),
         by_id = Map.new(requests, &{&1.id, &1}),
         selected = Enum.map(ordered, &Map.fetch!(by_id, &1.id)),
         {:ok, _} <- CMS.Review.Source.register_docs_batch(selected) do
      {:ok, selected}
    else
      false -> {:error, CMS.ErrorCat.invalid_review_block()}
      {:error, _} = error -> error
    end
  end

  @doc "Loads a request only while it is current and its private payload is live."
  @spec current(Ecto.UUID.t()) :: {:ok, ArtimentReview.t()} | {:error, term()}
  def current(request_id) when is_binary(request_id) do
    now = DateTime.utc_now(:second)

    case Repo.one(
           from(request in ArtimentReview,
             where:
               request.id == ^request_id and is_nil(request.replaced_at) and
                 request.payload_expires_at > ^now
           )
         ) do
      %ArtimentReview{} = request -> {:ok, request}
      nil -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def current(_request_id), do: {:error, CMS.ErrorCat.invalid_review_block()}

  @doc "Validates the frozen request and current scope before a dead effect is requeued."
  def validate_recovery_event(%{resource_type: "artiment_review"} = event) do
    with true <- Repo.in_transaction?(),
         {:ok, request_id} <- Ecto.UUID.cast(event.resource_id),
         true <- event.data["request_id"] == request_id,
         %ArtimentReview{} = request <-
           Repo.one(
             from(request in ArtimentReview,
               where: request.id == ^request_id,
               lock: "FOR SHARE"
             )
           ),
         true <- request.operation_ref == event.operation_ref,
         true <- is_nil(request.replaced_at) and is_nil(request.outdated_at),
         true <- DateTime.compare(request.payload_expires_at, DateTime.utc_now(:second)) == :gt,
         true <- recoverable_state?(request),
         true <- event.data["directed"] != "v1" or request.state != :running,
         {:ok, :pass} <- CMS.Review.Results.validate_current_target(request) do
      {:ok, :pass}
    else
      _ -> {:error, :review_request_not_recoverable}
    end
  end

  def validate_recovery_event(_event), do: {:error, :review_request_not_recoverable}

  defp recoverable_state?(%ArtimentReview{state: state, payload: payload})
       when state in [:queued, :running] and is_map(payload) do
    map_size(payload) > 0
  end

  defp recoverable_state?(%ArtimentReview{state: :completed, result: result})
       when is_map(result) do
    map_size(result) > 0
  end

  defp recoverable_state?(_request), do: false

  @doc "Returns the latest current review request for one canonical resource scope."
  def current_for_scope(attrs) when is_map(attrs) do
    query =
      attrs
      |> Map.put(:target_type, attrs.type)
      |> current_scope_query()
      |> order_by([request], desc: request.inserted_at, desc: request.id)
      |> limit(1)

    {:ok, Repo.one(query)}
  end

  def current_for_scope(_attrs), do: {:error, CMS.ErrorCat.invalid_review_block()}

  @doc "Lists preserved checks for one resource and scope, newest first."
  def history_for_scope(attrs, limit, offset)
      when is_map(attrs) and is_integer(limit) and limit in 1..100 and is_integer(offset) and
             offset >= 0 do
    query =
      attrs
      |> Map.put(:target_type, attrs.type)
      |> target_scope_query()
      |> order_by([request], desc: request.inserted_at, desc: request.id)
      |> limit(^limit)
      |> offset(^offset)

    {:ok, Repo.all(query)}
  end

  def history_for_scope(_attrs, _limit, _offset) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Marks checks against the previous public content outdated in the owner transaction."
  def mark_content_changed_in_transaction(target) when is_map(target) do
    with true <- Repo.in_transaction?(),
         query <- target_query(target) do
      invalidate_content(query)
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def mark_content_changed_in_transaction(_target) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "同一发布事务内，按文章及请求身份锁定所有历史审核，再按原语义失效。"
  def mark_docs_changed_batch_in_transaction(ids) when is_list(ids) do
    cond do
      not Repo.in_transaction?() ->
        {:error, CMS.ErrorCat.review_transition_requires_transaction()}

      ids == [] ->
        {:ok, :pass}

      true ->
        query =
          from(r in ArtimentReview, where: r.target_type == :article and r.article_id in ^ids)

        Repo.all(
          from(r in query,
            where: is_nil(r.replaced_at) or is_nil(r.outdated_at),
            order_by: [r.article_id, r.id],
            lock: "FOR UPDATE",
            select: r.id
          )
        )

        invalidate_content(query)
    end
  end

  defp invalidate_content(query) do
    now = DateTime.utc_now(:second)

    Repo.update_all(
      from(request in query, where: is_nil(request.replaced_at)),
      set: [replaced_at: now, payload: %{}, updated_at: now]
    )

    Repo.update_all(
      from(request in query, where: is_nil(request.outdated_at)),
      set: [outdated_at: now, updated_at: now]
    )

    {:ok, :pass}
  end

  @doc "Lists current CMS requests that require human attention in one authorized scope."
  def pending_for_scope(attrs, limit \\ 50, offset \\ 0)

  def pending_for_scope(attrs, limit, offset)
      when is_map(attrs) and is_integer(limit) and limit in 1..100 and is_integer(offset) and
             offset >= 0 do
    query =
      from(request in ArtimentReview,
        where:
          is_nil(request.replaced_at) and
            (request.state == :failed or
               (not is_nil(request.applied_at) and
                  (fragment("?->>'status' IN ('suspect', 'uncertain')", request.result) or
                     (fragment("?->>'review_mode' = 'human_first'", request.policy_snapshot) and
                        fragment(
                          "?->>'trigger' IN ('publish', 'binding')",
                          request.policy_snapshot
                        ) and
                        fragment("?->>'status' = 'clear'", request.result))))),
        order_by: [desc: request.inserted_at, desc: request.id],
        limit: ^limit,
        offset: ^offset
      )

    query =
      case Map.get(attrs, :community_id) do
        nil -> where(query, [request], is_nil(request.community_id))
        community_id -> where(query, [request], request.community_id == ^community_id)
      end

    {:ok, Repo.all(query)}
  end

  def pending_for_scope(_attrs, _limit, _offset) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Fails expired queued work and clears its private payload so it remains reviewable."
  @spec expire_payloads(pos_integer()) :: {:ok, non_neg_integer()} | {:error, term()}
  def expire_payloads(batch_size) when is_integer(batch_size) and batch_size > 0 do
    now = DateTime.utc_now(:second)

    ids =
      Repo.all(
        from(request in ArtimentReview,
          where:
            is_nil(request.replaced_at) and request.payload_expires_at <= ^now and
              request.state in [:queued, :running],
          order_by: [asc: request.payload_expires_at, asc: request.id],
          limit: ^batch_size,
          select: request.id
        )
      )

    if ids == [] do
      {:ok, 0}
    else
      {count, _} =
        Repo.update_all(
          from(request in ArtimentReview,
            where:
              request.id in ^ids and is_nil(request.replaced_at) and
                request.state in [:queued, :running]
          ),
          set: [
            state: :failed,
            result: %{"error" => "payload_expired"},
            payload: %{},
            updated_at: now
          ]
        )

      {:ok, count}
    end
  end

  def expire_payloads(_batch_size), do: {:error, CMS.ErrorCat.invalid_review_block()}

  @doc "Runs one queued request through ReviewBot and stores only its bounded opinion."
  @spec process(Ecto.UUID.t()) ::
          {:ok, :stale | :completed | ArtimentReview.t()} | {:error, term()}
  def process(request_id) when is_binary(request_id) do
    case current(request_id) do
      {:ok, %ArtimentReview{state: :completed} = request} -> {:ok, request}
      {:ok, %ArtimentReview{} = request} -> run_current(request)
      {:error, _reason} -> {:ok, :stale}
    end
  end

  def process(_request_id), do: {:error, CMS.ErrorCat.invalid_review_block()}

  @doc "定向审核在同一事务中校验、领取并准备图片。签名失败回滚领取，外部调用在提交后执行。"
  def process_directed(event) do
    case Repo.transact_result(fn -> prepare_directed(event) end) do
      {:ok, :completed} -> {:ok, :completed}
      {:ok, {request, payload}} -> submit_review(request, payload)
      {:error, :external_unknown} = error -> error
      {:error, reason} -> {:error, {:pre_dispatch, reason}}
    end
  end

  defp prepare_directed(event) do
    case lock_current(event.resource_id) do
      %ArtimentReview{state: :running} ->
        {:error, :external_unknown}

      %ArtimentReview{state: :completed} ->
        with {:ok, :pass} <- validate_recovery_event(event) do
          {:ok, :completed}
        end

      %ArtimentReview{state: :queued} = request ->
        with {:ok, :pass} <- validate_recovery_event(event),
             {:ok, claimed} <- claim(request),
             {:ok, payload} <- CMS.Review.Media.attach_signed_urls(claimed.payload) do
          {:ok, {claimed, payload}}
        end

      _ ->
        {:error, :review_request_not_recoverable}
    end
  end

  @doc "Ends all current requests for one target scope inside the owning resource transaction."
  @spec supersede_scope_in_transaction(map(), Ecto.UUID.t()) :: {:ok, :pass} | {:error, term()}
  def supersede_scope_in_transaction(attrs, operation_ref)
      when is_map(attrs) and is_binary(operation_ref) do
    with true <- Repo.in_transaction?(),
         query <- current_scope_query(Map.put(attrs, :target_type, attrs.type)) do
      Repo.all(lock(query))
      now = DateTime.utc_now(:second)

      Repo.update_all(query,
        set: [replaced_at: now, payload: %{}, updated_at: now]
      )

      {:ok, :pass}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def supersede_scope_in_transaction(_attrs, _operation_ref) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Returns and locks current requests for one typed target scope in an owner transaction."
  @spec current_for_scope_in_transaction(map()) :: {:ok, [ArtimentReview.t()]} | {:error, term()}
  def current_for_scope_in_transaction(attrs) when is_map(attrs) do
    with true <- Repo.in_transaction?(),
         query <- current_scope_query(Map.put(attrs, :target_type, attrs.type)) do
      {:ok, Repo.all(lock(query))}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def current_for_scope_in_transaction(_attrs) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Claims one current request without allowing superseded or expired work to run."
  @spec claim_in_transaction(Ecto.UUID.t()) :: {:ok, ArtimentReview.t()} | {:error, term()}
  def claim_in_transaction(request_id) when is_binary(request_id) do
    with true <- Repo.in_transaction?(),
         %ArtimentReview{replaced_at: nil} = request <- lock_current(request_id),
         true <-
           DateTime.compare(request.payload_expires_at, DateTime.utc_now(:second)) == :gt,
         {:ok, claimed} <- claim(request) do
      {:ok, claimed}
    else
      false -> {:error, CMS.ErrorCat.invalid_review_block()}
      nil -> {:error, CMS.ErrorCat.invalid_review_block()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def claim_in_transaction(_request_id) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Stores one completed opinion while the caller holds the resource transaction."
  @spec complete_in_transaction(Ecto.UUID.t(), map()) ::
          {:ok, ArtimentReview.t()} | {:error, term()}
  def complete_in_transaction(request_id, result) when is_binary(request_id) and is_map(result) do
    with true <- Repo.in_transaction?(),
         %ArtimentReview{state: state, replaced_at: nil} = request <- lock_current(request_id),
         true <- state == :running,
         {:ok, updated} <-
           request
           |> ArtimentReview.changeset(%{state: :completed, result: result, payload: %{}})
           |> Repo.update() do
      {:ok, updated}
    else
      false -> {:error, CMS.ErrorCat.invalid_review_block()}
      nil -> {:error, CMS.ErrorCat.invalid_review_block()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def complete_in_transaction(_request_id, _result) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Stores a terminal provider failure and clears its private input payload."
  @spec fail_in_transaction(Ecto.UUID.t(), map()) :: {:ok, ArtimentReview.t()} | {:error, term()}
  def fail_in_transaction(request_id, failure) when is_binary(request_id) and is_map(failure) do
    with true <- Repo.in_transaction?(),
         %ArtimentReview{state: :running, replaced_at: nil} = request <- lock_current(request_id),
         {:ok, updated} <-
           request
           |> ArtimentReview.changeset(%{state: :failed, result: failure, payload: %{}})
           |> Repo.update() do
      {:ok, updated}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      nil -> {:error, CMS.ErrorCat.invalid_review_block()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def fail_in_transaction(_request_id, _failure) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Marks a current completed request applied exactly once."
  @spec mark_applied_in_transaction(Ecto.UUID.t()) ::
          {:ok, ArtimentReview.t()} | {:error, term()}
  def mark_applied_in_transaction(request_id) when is_binary(request_id) do
    with true <- Repo.in_transaction?(),
         %ArtimentReview{state: :completed, applied_at: nil, replaced_at: nil} = request <-
           lock_current(request_id),
         {:ok, updated} <-
           request
           |> ArtimentReview.changeset(%{applied_at: DateTime.utc_now(:second)})
           |> Repo.update() do
      {:ok, updated}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      nil -> {:error, CMS.ErrorCat.invalid_review_block()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def mark_applied_in_transaction(_request_id) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp validate_attrs(attrs) do
    now = DateTime.utc_now(:second)

    attrs =
      Map.merge(
        %{
          id: Ecto.UUID.generate(),
          state: :queued,
          payload_expires_at: DateTime.add(now, 86_400, :second),
          payload: %{}
        },
        attrs
      )

    changeset = ArtimentReview.changeset(%ArtimentReview{}, attrs)

    if changeset.valid? do
      {:ok, attrs}
    else
      {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp supersede_current(%{target_type: :comment}, %{new_comment: true}), do: {:ok, :pass}

  defp supersede_current(attrs, _opts) do
    now = DateTime.utc_now(:second)
    query = current_scope_query(attrs)
    Repo.all(lock(query))

    Repo.update_all(query,
      set: [replaced_at: now, payload: %{}, updated_at: now]
    )

    {:ok, :pass}
  end

  defp insert_request(attrs) do
    request = %ArtimentReview{id: attrs.id}

    case Repo.insert(ArtimentReview.changeset(request, attrs)) do
      {:ok, request} -> {:ok, request}
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp lock(query), do: Ecto.Query.lock(query, "FOR UPDATE")

  defp run_current(%ArtimentReview{id: request_id} = request) do
    with {:ok, {:ok, _claimed}} <- Repo.transaction(fn -> claim_in_transaction(request_id) end),
         {:ok, payload} <- CMS.Review.Media.attach_signed_urls(request.payload) do
      submit_review(request, payload)
    else
      {:error, _reason} = error -> error
      other -> {:error, {:artiment_review_failed, other}}
    end
  end

  defp submit_review(request, payload) do
    with {:ok, opinion} <- ReviewBot.check(payload, request.policy_snapshot),
         {:ok, applied} <-
           CMS.Review.apply_result_internal(request.id, normalize_opinion(opinion)) do
      {:ok, applied}
    end
  end

  defp normalize_opinion(opinion) do
    %{
      "status" => Atom.to_string(opinion.status),
      "sus_notes" =>
        Enum.map(opinion.sus_notes, fn note ->
          %{
            "type" => to_string(note.type),
            "evidence" => note.evidence,
            "explanation" => note.explanation
          }
        end),
      "coverage" =>
        Map.new(opinion.coverage, fn {key, value} ->
          {Atom.to_string(key), Atom.to_string(value)}
        end),
      "summary" => opinion.summary
    }
  end

  defp claim(%ArtimentReview{state: :queued} = request) do
    request
    |> ArtimentReview.changeset(%{state: :running})
    |> Repo.update()
  end

  defp claim(%ArtimentReview{state: :running} = request), do: {:ok, request}
  defp claim(_request), do: {:error, CMS.ErrorCat.invalid_review_block()}

  defp current_scope_query(%{target_type: :article, article_id: article_id} = attrs) do
    query =
      from(request in ArtimentReview,
        where:
          request.target_type == :article and request.article_id == ^article_id and
            is_nil(request.replaced_at)
      )

    scope_query(query, attrs)
  end

  defp current_scope_query(%{target_type: :comment, comment_id: comment_id} = attrs) do
    query =
      from(request in ArtimentReview,
        where:
          request.target_type == :comment and request.comment_id == ^comment_id and
            is_nil(request.replaced_at)
      )

    scope_query(query, attrs)
  end

  defp current_scope_query(_attrs), do: from(request in ArtimentReview, where: false)

  defp target_scope_query(attrs) do
    attrs
    |> target_query()
    |> scope_query(attrs)
  end

  defp target_query(%{type: :article, article_id: id}) do
    from(request in ArtimentReview,
      where: request.target_type == :article and request.article_id == ^id
    )
  end

  defp target_query(%{type: :comment, comment_id: id}) do
    from(request in ArtimentReview,
      where: request.target_type == :comment and request.comment_id == ^id
    )
  end

  defp target_query(_attrs), do: from(request in ArtimentReview, where: false)

  defp scope_query(query, %{community_id: nil}) do
    where(query, [request], is_nil(request.community_id))
  end

  defp scope_query(query, %{community_id: community_id}) do
    where(query, [request], request.community_id == ^community_id)
  end

  defp scope_query(query, _attrs), do: query

  defp lock_current(request_id) do
    Repo.one(
      from(request in ArtimentReview,
        where: request.id == ^request_id and is_nil(request.replaced_at),
        lock: "FOR UPDATE"
      )
    )
  end
end
