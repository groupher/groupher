defmodule GroupherServer.CMS.Articles.EditMention do
  @moduledoc """
  普通文章编辑只认领本次新增的提及实例。原选版、编辑者和收件人资格随发布事务提交。

      已公开编辑 -> Receipt 与冻结渠道 -> 隔离 EventHub 工作 -> 站内读取
  """

  use GroupherServer.EventHub, key: :article_edit_mention, test_only: false
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, EventHub, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.MentionAudience
  alias CMS.Model.{Article, BindingInstance}
  alias CMS.Model.Mentions.{Receipt, Relation}

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @threads ~w(post blog changelog doc)
  @identity [:instance_ref, :scope_ref]
  @original [:article_ref, :thread, :selection_ref, :recipient_id, :actor_id, :occurrence_ref]
  @channel [:generation, :enabled, :preference_ref]
  @audience [:private_boundary, :private_member_id]

  event(:article_edit_mention_waiting,
    required: @identity ++ @original,
    identity: @identity,
    compare: @original,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  event(:article_edit_mention_recorded,
    required: @identity ++ @original,
    identity: @identity,
    optional: @channel ++ @audience,
    compare: @original ++ @channel ++ @audience,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  event(:article_edit_mention_retracted,
    required: @identity ++ [:origin_ref],
    identity: @identity,
    compare: [:origin_ref],
    validator: :valid_retraction?,
    require_suboperation: true,
    retention: :retain
  )

  listen([
    :article_edit_mention_recorded,
    :article_edit_mention_retracted,
    :article_publication_mention_recorded,
    :article_publication_mention_retracted
  ])

  @doc "复用同一事件合同，仅由默认 Outbox 持有执行权。"
  def source_contract, do: %{__event_hub__() | listener: nil}

  @doc "发布和编辑共用同一发生及原渠道校验。"
  def enabled?, do: EventHub.comment_outbox_ready?() or controlled?()

  defp controlled? do
    match?({:ok, _}, EventHub.live_registry(:direct_mentions)) or
      (@test_build and Application.get_env(:groupher_server, :article_edit_mention_joint, false))
  end

  def registry! do
    case EventHub.live_registry(:direct_mentions) do
      {:ok, registry} -> registry
      {:error, :event_hub_disabled} -> fixture_registry!()
    end
  end

  if @test_build do
    defp fixture_registry! do
      EventHub.assemble_fixture!(
        [__MODULE__, CMS.Articles.PublicationMentionSource],
        [article_edit_mention: :runner],
        [
          article_edit_mention_waiting: "等待原编辑范围首次合法公开",
          article_publication_mention_waiting: "等待原发布范围首次合法公开"
        ],
        [],
        %{instance: "meh-05", build: "article-edit-v1"}
      )
    end
  else
    defp fixture_registry!, do: raise(ArgumentError, "direct mention registry is disabled")
  end

  defp write_registry! do
    if controlled?(), do: registry!(), else: EventHub.comment_outbox!()
  end

  defp event_registry!(%{expected_routes: %{"unused_reason" => reason}})
       when reason in ["原编辑等待公开", "原发布等待公开", "原事务已登记文章 Outbox"] do
    EventHub.comment_outbox!()
  end

  defp event_registry!(_), do: registry!()

  defp verify_stored(record), do: EventHub.verify_source(event_registry!(record), record)

  defp source_event(id, type) do
    event_type = Atom.to_string(type)

    case Repo.get(EventHub.Model.Event, id) do
      %EventHub.Model.Event{type: ^event_type} = stored -> verify_stored(stored)
      _ -> {:error, :invalid_source}
    end
  end

  def valid?(data) do
    data.thread in @threads and
      Enum.all?(
        [data.article_ref, data.selection_ref, data.instance_ref, data.occurrence_ref],
        &uuid?/1
      ) and
      Enum.all?([data.scope_ref, data.recipient_id, data.actor_id], &positive?/1) and
      data.actor_id != data.recipient_id and channel_valid?(data) and audience_valid?(data)
  end

  def valid_retraction?(data) do
    uuid?(data.instance_ref) and uuid?(data.origin_ref) and positive?(data.scope_ref)
  end

  defp channel_valid?(%{generation: generation, enabled: enabled, preference_ref: ref}) do
    positive?(generation) and is_boolean(enabled) and uuid?(ref)
  end

  defp channel_valid?(data), do: Map.take(data, @channel) == %{}

  defp audience_valid?(%{private_boundary: boundary, private_member_id: member}) do
    positive?(boundary) and positive?(member)
  end

  defp audience_valid?(data), do: Map.take(data, @audience) == %{}

  defp positive?(id), do: is_integer(id) and id > 0
  defp uuid?(id), do: is_binary(id) and Ecto.UUID.cast(id) == {:ok, id}

  alias CMS.Mentions.Persist
  alias EventHub.Meta

  @doc "只捕获本次差量，已存在且缺原凭据的关系留作历史对账。"
  def capture(selection, source, prior, result, editor, type \\ :edit) do
    {thread, id, scope, snapshot} = selection.selection_key
    previous = MapSet.new(prior, & &1.id)

    new =
      Enum.filter(result.current, fn edge ->
        edge.reference_type == :inline_mention and is_integer(edge.target_user_id) and
          edge.target_user_id not in [editor, source.author_id] and
          not MapSet.member?(previous, edge.id)
      end)

    fact = %{
      target_type: thread,
      target_ref: id,
      scope_type: :binding,
      scope_ref: scope.instance_id,
      selection_ref: snapshot,
      occurrence_type: type,
      occurrence_ref: occurrence_ref(thread, type, snapshot, selection.operation_ref),
      operation_ref: selection.operation_ref,
      occurred_at: selection.mentioned_at
    }

    with {:ok, _} <- retract(result.removed, selection.operation_ref) do
      case new do
        [] ->
          {:ok, :unchanged}

        _ ->
          with {:ok, audience} <- MentionAudience.capture(scope.community_id, new) do
            capture_visible(audience, new, fact, editor)
          end
      end
    end
  end

  defp capture_visible(:public, rows, fact, editor) do
    with {:ok, targets} <- locations(fact.target_type, nil, [fact.scope_ref]) do
      if targets[fact.scope_ref] do
        record(rows, fact, editor)
      else
        wait_for_public(rows, fact, editor)
      end
    end
  end

  defp capture_visible({rows, proofs}, _, fact, editor) do
    with %User{} = actor <- Repo.get(User, editor),
         {:ok, targets} <- locations(fact.target_type, actor, [fact.scope_ref]) do
      if targets[fact.scope_ref] do
        record(rows, Map.put(fact, :audience, proofs), editor)
      else
        {:ok, :unavailable}
      end
    else
      nil -> {:error, :invalid_source}
      {:error, _} = error -> error
    end
  end

  defp occurrence_ref(_, :publication, snapshot, _), do: snapshot
  defp occurrence_ref(:doc, :edit, snapshot, _), do: snapshot
  defp occurrence_ref(_, :edit, _, operation), do: operation

  defp waiting_type(:publication), do: :article_publication_mention_waiting
  defp waiting_type(:edit), do: :article_edit_mention_waiting
  defp recorded_type(:publication), do: :article_publication_mention_recorded
  defp recorded_type(:edit), do: :article_edit_mention_recorded

  defp occurrence_type(type)
       when type in [:article_publication_mention_waiting, :article_publication_mention_recorded] do
    :publication
  end

  defp occurrence_type(_), do: :edit

  defp wait_for_public([], _, _), do: {:ok, :unchanged}

  defp wait_for_public(rows, fact, editor) do
    registry = write_registry!()

    each(rows, fn row ->
      write(
        registry,
        waiting_type(fact.occurrence_type),
        fact,
        row.id,
        row.target_user_id,
        editor,
        %{}
      )
    end)
  end

  @doc "解除审核时只恢复仍连续、尚未认领且原范围已公开的编辑提及。"
  def finish_review(%{type: :article, target: %Article{thread: thread, id: id}})
      when thread in [:post, :blog, :changelog, :doc] do
    if enabled?() do
      release_waiting(id, thread, nil, DateTime.utc_now(:second))
    else
      {:ok, :disabled}
    end
  end

  def finish_review(_), do: {:ok, :unchanged}

  defp release_waiting(article, thread, cursor, time) do
    query =
      from(e in EventHub.Model.Event,
        join: edge in Relation,
        on:
          edge.source_article_id == ^article and
            fragment("?::text", edge.id) == e.suboperation_ref,
        left_join: receipt in Receipt,
        on: receipt.instance_id == edge.id and receipt.occurrence_type in [:edit, :publication],
        where:
          e.type in ["article_edit_mention_waiting", "article_publication_mention_waiting"] and
            is_nil(receipt.instance_id),
        order_by: [edge.target_user_id, e.id],
        limit: 50,
        select: {e, edge}
      )

    query = after_recipient(query, cursor)
    rows = Repo.all(query)
    scopes = Enum.map(rows, fn {e, _} -> e.payload["scope_ref"] end)

    with {:ok, targets} <- locations(thread, nil, scopes),
         {:ok, _} <- each(rows, &release_one(&1, targets, time, thread)) do
      case rows do
        [] ->
          {:ok, :released}

        rows when length(rows) < 50 ->
          {:ok, :released}

        rows ->
          {event, edge} = List.last(rows)
          release_waiting(article, thread, {edge.target_user_id, event.id}, time)
      end
    end
  end

  defp after_recipient(query, nil), do: query

  defp after_recipient(query, {recipient, id}) do
    from([e, edge] in query,
      where:
        edge.target_user_id > ^recipient or (edge.target_user_id == ^recipient and e.id > ^id)
    )
  end

  defp release_one({stored, edge}, targets, time, thread) do
    with {:ok, origin} <- verify_stored(stored),
         true <- valid_origin?(origin),
         data = origin.payload,
         true <- data.instance_ref == edge.id and to_string(thread) == data.thread do
      case targets[data.scope_ref] do
        %{article_id: id, snapshot_id: snapshot} when id == data.article_ref ->
          type = occurrence_type(origin.type)

          cond do
            type == :publication and snapshot != data.selection_ref ->
              {:ok, :superseded}

            edge_valid?(edge, data, snapshot) ->
              record(
                [edge],
                %{
                  target_type: thread,
                  target_ref: id,
                  scope_type: :binding,
                  scope_ref: data.scope_ref,
                  selection_ref: snapshot,
                  occurrence_type: type,
                  occurrence_ref: data.occurrence_ref,
                  operation_ref: origin.meta.operation_ref,
                  occurred_at: time
                },
                data.actor_id
              )

            true ->
              {:error, :invalid_source}
          end

        _ ->
          {:ok, :not_public}
      end
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp record([], _, _), do: {:ok, :unchanged}

  defp record(rows, fact, editor) do
    with {:ok, receipts} <- Persist.attach(rows, [], fact),
         {:ok, channels} <-
           Messaging.comment_channels_in_transaction(Enum.map(receipts, & &1.recipient_id)) do
      registry = write_registry!()

      each(receipts, fn receipt ->
        write(
          registry,
          recorded_type(fact.occurrence_type),
          fact,
          receipt.instance_id,
          receipt.recipient_id,
          editor,
          Map.fetch!(channels, receipt.recipient_id)
        )
      end)
    end
  end

  defp write(registry, type, fact, instance, recipient, editor, channel) do
    data = %{
      article_ref: fact.target_ref,
      thread: Atom.to_string(fact.target_type),
      selection_ref: fact.selection_ref,
      instance_ref: instance,
      scope_ref: fact.scope_ref,
      recipient_id: recipient,
      actor_id: editor,
      occurrence_ref: fact.occurrence_ref
    }

    meta = %Meta{
      operation_ref: fact.operation_ref,
      occurred_at: fact.occurred_at,
      suboperation_ref: instance
    }

    data = Map.merge(data, get_in(fact, [:audience, recipient]) || %{})
    key = {:mention, instance, fact.scope_ref}

    with {:ok, _} <- Messaging.freeze_email_source_in_transaction(recipient, key) do
      persist_notice(registry, type, Map.merge(data, channel), meta)
    end
  end

  defp persist_notice(registry, type, data, meta) do
    with {:ok, event} <- EventHub.persist(registry, type, 1, data, meta) do
      if registry == EventHub.comment_outbox!() do
        with {:ok, _} <- CMS.Articles.MentionOutbox.enqueue(event, type),
             {:ok, _} <- EventHub.settle_source_only(registry, event.id) do
          {:ok, event}
        end
      else
        {:ok, event}
      end
    end
  end

  @doc "关闭原逻辑实例时，在同一事务登记一次编辑提及撤回。"
  def closed(instances, operation) do
    if enabled?() do
      ids = Enum.map(instances, & &1.id)

      query =
        from(e in EventHub.Model.Event,
          join: receipt in Receipt,
          on:
            receipt.occurrence_type in [:edit, :publication] and receipt.scope_type == :binding and
              receipt.scope_ref in ^ids and
              fragment("?::text", receipt.instance_id) == e.suboperation_ref
        )

      retract_origins(query, operation)
    else
      {:ok, :disabled}
    end
  end

  defp retract([], _), do: {:ok, :unchanged}

  defp retract(ids, operation) do
    query = from(e in EventHub.Model.Event, where: e.suboperation_ref in ^ids)
    retract_origins(query, operation)
  end

  defp retract_origins(query, operation) do
    origins =
      Repo.all(
        from(e in query,
          left_join: terminal in EventHub.Model.Event,
          on:
            terminal.type in [
              "article_edit_mention_retracted",
              "article_publication_mention_retracted"
            ] and terminal.causation_id == e.id,
          where:
            e.type in ["article_edit_mention_recorded", "article_publication_mention_recorded"] and
              is_nil(terminal.id)
        )
      )

    time = DateTime.utc_now(:second)

    each(origins, fn origin ->
      persist_notice(
        write_registry!(),
        if(origin.type == "article_publication_mention_recorded",
          do: :article_publication_mention_retracted,
          else: :article_edit_mention_retracted
        ),
        %{
          instance_ref: origin.suboperation_ref,
          scope_ref: origin.payload["scope_ref"],
          origin_ref: origin.id
        },
        %Meta{
          operation_ref: operation,
          occurred_at: time,
          suboperation_ref: origin.suboperation_ref,
          causation_id: origin.id
        }
      )
    end)
  end

  defp each(rows, run) do
    Enum.reduce_while(rows, {:ok, :recorded}, fn row, result ->
      case run.(row) do
        {:ok, _} -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "按原 R 与同一逻辑范围的持久事件确定文章编辑来源。"
  def inbox_notice_ids(recipient, rows) do
    keys =
      for %{scope: {"binding", scope}, reasons: [{"mention", id, _}]} = row <- rows,
          into: %{},
          do: {Jason.encode!([id, scope]), row}

    grouped =
      Repo.all(
        from(e in EventHub.Model.Event,
          where:
            e.type in ["article_edit_mention_recorded", "article_publication_mention_recorded"] and
              e.business_key in ^Map.keys(keys)
        )
      )

    comment_keys = inbox_comment_keys(recipient, grouped)

    Enum.reduce_while(grouped, {:ok, MapSet.new()}, fn record, {:ok, result} ->
      row = Map.fetch!(keys, record.business_key)
      {type, occurrence} = row.occurrence

      with true <- enabled?(),
           {:ok, event} <- verify_stored(record),
           true <- valid_origin?(event),
           true <- type == Atom.to_string(occurrence_type(event.type)),
           true <-
             event.payload.recipient_id == recipient and
               event.payload.occurrence_ref == occurrence,
           true <- actor_matches?(row, event.payload),
           true <- DateTime.compare(event.meta.occurred_at, row.occurred_at) == :eq,
           false <-
             MapSet.member?(
               comment_keys,
               {event.payload.scope_ref, occurrence, event.payload.instance_ref}
             ) do
        {:cont, {:ok, MapSet.put(result, row.notice_id)}}
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp inbox_comment_keys(_, []), do: MapSet.new()

  defp inbox_comment_keys(recipient, records) do
    occurrences = Enum.map(records, & &1.payload["occurrence_ref"])

    Repo.all(
      from(e in EventHub.Model.Event,
        where:
          e.type == "post_comment_noticed" and
            fragment("?->>'recipient_id' = ?", e.payload, ^Integer.to_string(recipient)) and
            fragment(
              "?->>'occurrence_ref' = ANY(?)",
              e.payload,
              type(^occurrences, {:array, :string})
            ),
        select: e.payload
      )
    )
    |> MapSet.new(&{&1["scope_ref"], &1["occurrence_ref"], &1["relation_ref"]})
  end

  @doc """
  在收件人事务内批量校验编辑来源与原渠道凭据。只为获准的原逻辑范围返回定位。
  """
  def proofs(recipient, rows, registry)
      when is_integer(recipient) and recipient > 0 and length(rows) <= 500 do
    with true <- Repo.in_transaction?(),
         %User{} = viewer <- Repo.get(User, recipient),
         {:ok, origins} <- read_origins(rows, recipient, registry),
         scopes = Enum.map(origins, fn {_, origin} -> origin.payload.scope_ref end),
         {:ok, dependencies} <- CMS.Articles.PostInboxAccess.binding_dependencies(scopes),
         {:ok, places} <- read_locations(origins, viewer) do
      ids = Enum.map(origins, fn {_, origin} -> origin.payload.instance_ref end)
      evidence = receipts(ids, recipient)
      read_proofs(origins, places, evidence, dependencies)
    else
      _ -> {:error, :unavailable}
    end
  end

  def proofs(_, _, _), do: {:error, :unavailable}

  defp verify_read_source(%{expected_routes: %{"unused_reason" => "原事务已登记文章 Outbox"}} = record, _) do
    verify_stored(record)
  end

  defp verify_read_source(record, nil), do: verify_stored(record)
  defp verify_read_source(record, registry), do: EventHub.verify_source(registry, record)

  defp read_origins(rows, recipient, registry) do
    rows
    |> Enum.reduce_while({:ok, []}, fn
      %{
        scope: {"binding", scope},
        occurrence: {type, occurrence},
        reasons: [{"mention", id, generation}]
      } = row,
      {:ok, inputs}
      when type in ["edit", "publication"] and is_integer(scope) and scope > 0 and
             (generation == :email or (is_integer(generation) and generation > 0)) ->
        if uuid?(id) and uuid?(occurrence) do
          {:cont, {:ok, [{row, Jason.encode!([id, scope]), generation} | inputs]}}
        else
          {:halt, {:error, :unavailable}}
        end

      _, _ ->
        {:halt, {:error, :unavailable}}
    end)
    |> origins(recipient, registry)
  end

  defp origins({:error, _} = error, _, _), do: error

  defp origins({:ok, inputs}, recipient, registry) do
    keys = Enum.map(inputs, &elem(&1, 1))

    stored =
      Repo.all(
        from(e in EventHub.Model.Event,
          where:
            e.type in ["article_edit_mention_recorded", "article_publication_mention_recorded"] and
              e.business_key in ^keys
        )
      )
      |> Map.new(&{&1.business_key, &1})

    Enum.reduce_while(inputs, {:ok, []}, fn {row, key, generation}, {:ok, origins} ->
      with %EventHub.Model.Event{} = record <- stored[key],
           {:ok, origin} <- verify_read_source(record, registry),
           true <- valid_origin?(origin),
           %{recipient_id: ^recipient} = data <- origin.payload,
           true <- channel_matches?(data, generation),
           true <- data.occurrence_ref == elem(row.occurrence, 1),
           true <- elem(row.occurrence, 0) == Atom.to_string(occurrence_type(origin.type)),
           true <-
             actor_matches?(row, data) and
               DateTime.compare(origin.meta.occurred_at, row.occurred_at) == :eq do
        {:cont, {:ok, [{row, origin} | origins]}}
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp actor_matches?(%{reasons: [{"mention", _, :email}]}, _), do: true
  defp actor_matches?(row, data), do: row.actor_id == data.actor_id

  defp channel_matches?(%{generation: generation, enabled: enabled}, :email) do
    is_integer(generation) and generation > 0 and is_boolean(enabled)
  end

  defp channel_matches?(data, generation) do
    data[:generation] == generation and data[:enabled] == true
  end

  defp read_locations(origins, viewer) do
    origins
    |> Enum.group_by(fn {_, event} -> event.payload.thread end)
    |> Enum.reduce_while({:ok, %{}}, fn {type, rows}, {:ok, places} ->
      scopes = Enum.map(rows, fn {_, event} -> event.payload.scope_ref end)

      case locations(thread(type), viewer, scopes) do
        {:ok, matches} -> {:cont, {:ok, Map.merge(places, matches)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp read_proofs(origins, places, evidence, dependencies) do
    Enum.reduce_while(origins, {:ok, {%{}, %{}}}, fn {row, origin},
                                                     {:ok, {versions, locations}} ->
      data = origin.payload
      key = {data.instance_ref, data.scope_ref}

      with {receipt, edge} <- evidence[key],
           true <- receipt_valid?(receipt, origin) do
        place = places[data.scope_ref]
        versions = Map.put(versions, row.notice_id, Map.fetch!(dependencies, data.scope_ref))

        cond do
          receipt.revoked_at || receipt.withdrawn_at || is_nil(place) ||
              not MentionAudience.current?(data) ->
            {:cont, {:ok, {versions, locations}}}

          place.article_id == data.article_ref and edge_valid?(edge, data, place.snapshot_id) ->
            locator =
              place
              |> Map.take([:community, :inner_id, :title])
              |> Map.put(:thread, thread(data.thread))

            {:cont, {:ok, {versions, Map.put(locations, row.notice_id, locator)}}}

          true ->
            {:halt, {:error, :unavailable}}
        end
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
    |> case do
      {:ok, {versions, locations}} ->
        {:ok, {MapSet.new(Map.keys(locations)), versions, locations}}

      {:error, _} = error ->
        error
    end
  end

  @impl true
  def handle(event, callback) do
    with true <- enabled?() and Repo.in_transaction?() and callback.item_key == "main",
         {:ok, origin} <- original(event),
         {:ok, _} <- deliver(origin) do
      {:ok, :completed}
    else
      {:error, reason}
      when reason in [
             :temporarily_hidden,
             :unknown_channel,
             :topic_source_unverified,
             :direct_evidence_pending
           ] ->
        {:error, {:retry, reason}}

      _ ->
        {:error, {:failed, :invalid_source}}
    end
  end

  defp original(%{type: type} = event)
       when type in [:article_edit_mention_recorded, :article_publication_mention_recorded] do
    with {:ok, ^event} <- source_event(event.id, event.type),
         true <- valid_origin?(event) do
      {:ok, event}
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp original(%{type: type, payload: data, meta: meta} = event)
       when type in [:article_edit_mention_retracted, :article_publication_mention_retracted] do
    origin_type =
      if type == :article_publication_mention_retracted do
        :article_publication_mention_recorded
      else
        :article_edit_mention_recorded
      end

    with {:ok, ^event} <- source_event(event.id, event.type),
         true <-
           meta.causation_id == data.origin_ref and meta.suboperation_ref == data.instance_ref,
         {:ok, origin} <-
           source_event(data.origin_ref, origin_type),
         true <- valid_origin?(origin),
         true <-
           origin.payload.instance_ref == data.instance_ref and
             origin.payload.scope_ref == data.scope_ref do
      {:ok, origin}
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp valid_origin?(event) do
    expected =
      occurrence_ref(
        thread(event.payload.thread),
        occurrence_type(event.type),
        event.payload.selection_ref,
        event.meta.operation_ref
      )

    expected == event.payload.occurrence_ref and
      event.meta.suboperation_ref == event.payload.instance_ref and
      is_nil(event.meta.causation_id)
  end

  @doc "同次编辑的完整提及集合须分别通过原事件、实例和当前权限校验。"
  def topic_evidence(operation, scope, recipient) do
    mention_evidence(:post, :edit, operation, scope, recipient)
  end

  @doc "按原 Doc 快照及选择类型核验全部直接提及。"
  def doc_evidence(snapshot, scope, recipient, type) do
    mention_evidence(:doc, type, snapshot, scope, recipient)
  end

  defp mention_evidence(thread, type, operation, scope, recipient) do
    event_type = recorded_type(type)

    rows =
      Repo.all(
        from(r in Receipt,
          where: r.occurrence_type == ^type and r.source_type == ^thread,
          where: r.occurrence_ref == ^operation and r.scope_ref == ^scope,
          where: r.recipient_id == ^recipient
        )
      )

    Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, acc} ->
      key = Jason.encode!([row.instance_id, scope])

      with %EventHub.Model.Event{id: id} <-
             Repo.get_by(EventHub.Model.Event,
               type: Atom.to_string(event_type),
               business_key: key
             ),
           {:ok, origin} <- source_event(id, event_type),
           true <- valid_origin?(origin) and origin.payload.recipient_id == recipient,
           {:ok, state} <- evidence(origin),
           {:ok, proof} <- reason(state, origin.payload) do
        {:cont, {:ok, Map.put(acc, {:mention, row.instance_id}, proof)}}
      else
        _ -> {:halt, {:error, :direct_evidence_pending}}
      end
    end)
  end

  defp subscription_evidence(%{
         type: :article_edit_mention_recorded,
         payload: %{thread: "post"} = data
       }) do
    GroupherServer.Subs.edit_subscription_evidence_in_transaction(
      data.occurrence_ref,
      data.scope_ref,
      data.recipient_id
    )
  end

  defp subscription_evidence(_), do: {:ok, %{}}

  defp deliver(
         %{type: :article_edit_mention_recorded, payload: %{thread: "post"} = data} = origin
       ) do
    with {:ok, mentions} <- topic_evidence(data.occurrence_ref, data.scope_ref, data.recipient_id),
         true <- Map.has_key?(mentions, {:mention, data.instance_ref}),
         {:ok, subscriptions} <- subscription_evidence(origin) do
      project(origin, Map.merge(mentions, subscriptions))
    else
      false -> {:error, :direct_evidence_pending}
      {:error, _} = error -> error
    end
  end

  defp deliver(%{payload: %{thread: "doc"} = data} = origin) do
    with {:ok, mentions} <-
           doc_evidence(
             data.occurrence_ref,
             data.scope_ref,
             data.recipient_id,
             occurrence_type(origin.type)
           ),
         true <- Map.has_key?(mentions, {:mention, data.instance_ref}),
         {:ok, subscriptions} <-
           GroupherServer.Subs.doc_subscription_evidence_in_transaction(
             data.occurrence_ref,
             data.scope_ref,
             data.recipient_id
           ) do
      project(origin, Map.merge(mentions, subscriptions))
    else
      false -> {:error, :direct_evidence_pending}
      {:error, _} = error -> error
    end
  end

  defp deliver(origin) do
    data = origin.payload

    with {:ok, state} <- evidence(origin),
         {:ok, reason} <- reason(state, data) do
      project(origin, %{{:mention, data.instance_ref} => reason})
    end
  end

  defp project(origin, evidence) do
    data = origin.payload

    Messaging.reconcile_article_edit_mention_in_transaction(%{
      recipient_id: data.recipient_id,
      actor_id: data.actor_id,
      scope: {:binding, data.scope_ref},
      target_ref: data.article_ref,
      occurred_at: origin.meta.occurred_at,
      source: {occurrence_type(origin.type), data.occurrence_ref, evidence},
      proof: :confirmed
    })
  end

  defp evidence(origin) do
    data = origin.payload
    key = {data.instance_ref, data.scope_ref}

    with %BindingInstance{article_id: article} = scope <-
           Repo.get(BindingInstance, data.scope_ref),
         true <- article == data.article_ref,
         {:ok, :pass} <-
           CMS.Articles.MutationLock.admit([article], [scope.community_id], :exclusive),
         %BindingInstance{} = scope <- Repo.get(BindingInstance, data.scope_ref),
         %{^key => {receipt, edge}} <- receipts([data.instance_ref], data.recipient_id),
         true <- receipt_valid?(receipt, origin) do
      cond do
        receipt.revoked_at || receipt.withdrawn_at || scope.closed_at -> {:ok, :withdrawn}
        not MentionAudience.current?(data) -> {:ok, :withdrawn}
        is_nil(edge) -> {:error, :invalid_source}
        true -> current_evidence(origin, edge)
      end
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp current_evidence(%{payload: data}, edge) do
    with %User{} = viewer <- Repo.get(User, data.recipient_id),
         {:ok, scopes} <- locations(thread(data.thread), viewer, [data.scope_ref]),
         %{article_id: article, snapshot_id: snapshot} <- scopes[data.scope_ref],
         true <- article == data.article_ref and edge_valid?(edge, data, snapshot) do
      {:ok, :visible}
    else
      _ -> {:error, :temporarily_hidden}
    end
  end

  defp reason(:withdrawn, _) do
    {:ok, %{role: :proven, authorized: false, revoked: true, inbox: nil, email: nil}}
  end

  defp reason(:visible, data) do
    key = {:mention, data.instance_ref, data.scope_ref}

    with {:ok, state} <- Messaging.comment_channel_in_transaction(data),
         {:ok, email} <- Messaging.email_source_channel_in_transaction(data.recipient_id, key) do
      case state do
        :terminated ->
          {:ok, %{role: :proven, authorized: true, revoked: false, inbox: nil, email: email}}

        {:enabled, channel} ->
          {:ok, %{role: :proven, authorized: true, revoked: false, inbox: channel, email: email}}

        _ ->
          {:error, :unknown_channel}
      end
    end
  end

  defp receipts(ids, recipient) do
    Repo.all(
      from(r in Receipt,
        left_join: edge in Relation,
        on: edge.id == r.instance_id,
        where:
          r.instance_id in ^ids and r.scope_type == :binding and r.recipient_id == ^recipient,
        select: {r, edge}
      )
    )
    |> Map.new(fn {r, edge} -> {{r.instance_id, r.scope_ref}, {r, edge}} end)
  end

  defp receipt_valid?(receipt, origin) do
    data = origin.payload

    to_string(receipt.source_type) == data.thread and receipt.source_ref == data.article_ref and
      receipt.occurrence_type == occurrence_type(origin.type) and
      receipt.occurrence_ref == data.occurrence_ref and
      receipt.selection_ref == data.selection_ref and
      receipt.occurred_at == origin.meta.occurred_at
  end

  defp edge_valid?(%Relation{} = edge, data, snapshot) do
    edge.source_article_id == data.article_ref and edge.target_user_id == data.recipient_id and
      edge.reference_type == :inline_mention and edge.snapshot_id == snapshot
  end

  defp edge_valid?(_, _, _), do: false

  @doc "仅在原逻辑范围内返回当前授权位置，供编辑话题和直接提及共用。"
  def locations(_, _, []), do: {:ok, %{}}

  def locations(thread, viewer, scopes) do
    with %Ecto.Query{} = query <- CMS.Gate.scope(Article, viewer, :read, scope_context(thread)) do
      rows =
        Repo.all(
          from(
            [
              article,
              gate_community: community,
              gate_article_binding: binding,
              gate_article_public: head,
              gate_community_lifecycle: lifecycle
            ] in query,
            join: instance in BindingInstance,
            on:
              instance.id in ^scopes and instance.article_id == article.id and
                instance.community_id == community.id and instance.community_ref == community.ref and
                instance.physical_binding_id == binding.id and is_nil(instance.closed_at),
            select:
              {instance.id,
               %{
                 article_id: article.id,
                 snapshot_id: head.snapshot_id,
                 title: head.title,
                 community: community.slug,
                 community_id: community.id,
                 version: lifecycle.version,
                 inner_id: binding.inner_id
               }}
          )
        )

      {:ok, Map.new(rows)}
    end
  end

  defp scope_context(:doc), do: CMS.Gate.Context.Scope.Doc.public()
  defp scope_context(thread), do: CMS.Gate.Context.Scope.Article.public(thread)

  defp thread("post"), do: :post
  defp thread("blog"), do: :blog
  defp thread("changelog"), do: :changelog
  defp thread("doc"), do: :doc
end
