defmodule GroupherServer.Subs.TopicMatches do
  @moduledoc """
  隔离首发来源的站内话题匹配。只处理能够证明原版本的条件，不能核实的条目保持待查。

      P1 -> CMS 锁与当前授权 -> Search M1 -> 条件首次身份 -> 原事务交接
  """

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Search, Subs}
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias CMS.Model.{ArticleEvent, PostPublication}
  alias Subs.Model.Match
  alias Subs.TopicRules

  @doc "仅从隔离首发事实读取候选，调用者须持有事务并处理待查结果。"
  def claim_page(registry, source_id, cursor) when is_integer(cursor) and cursor >= 0 do
    with {:ok, root, fact} <- claim_source(registry, source_id),
         {:ok, candidates} <- Subs.Query.topic_candidates(fact, cursor),
         {:ok, page} <- TopicRules.page(candidates, cursor, 9_223_372_036_854_775_807),
         {:ok, results} <- match_original_selection(fact, page.items),
         {:ok, claims} <- save(registry, root, fact, page.items, results) do
      {:ok, %{claims: claims, next: page.next}}
    else
      false -> {:error, :topic_source_unverified}
      {:error, _} = error -> error
    end
  end

  @doc "独立续查待证条件，只允许原 P1 范围内的同一条件。"
  def claim_one(registry, source_id, condition_id)
      when is_integer(condition_id) and condition_id > 0 do
    with {:ok, root, fact} <- claim_source(registry, source_id),
         {:ok, rows} <- Subs.Query.topic_candidates(fact, condition_id - 1),
         candidates = Enum.take_while(rows, &(&1.condition_id == condition_id)),
         {:ok, results} <- match_original_selection(fact, candidates),
         {:ok, claims} <- save(registry, root, fact, candidates, results) do
      case Map.get(claims, condition_id) do
        :pending -> {:error, :topic_source_unverified}
        _ -> {:ok, :completed}
      end
    end
  end

  @doc "从已核验的恢复来源复用原选版、原条件和原话题匹配。"
  def recovery_claim(registry, root, fact, domain, cursor, mode) do
    if original_domain?(fact, domain) do
      with {:ok, fact} <- recovery_fact(registry, fact),
           {:ok, candidates} <- recovery_candidates(fact, cursor, mode),
           {:ok, results} <- match_original_selection(fact, candidates.items),
           {:ok, claims} <- save(registry, root, fact, candidates.items, results) do
        {:ok, %{claims: claims, next: candidates.next}}
      end
    else
      {:ok, %{claims: %{}, next: nil}}
    end
  end

  defp recovery_fact(registry, fact) do
    if Subs.TopicHistory.selection_registered?(fact.occurrence_ref) do
      with {:ok, history} when is_list(history) <-
             Subs.TopicHistory.load(registry, fact.occurrence_ref, :delivery) do
        {:ok, candidate_fact(registry, history)}
      end
    else
      {:ok, fact}
    end
  end

  defp recovery_candidates(fact, cursor, :page) do
    with {:ok, rows} <- Subs.Query.topic_candidates(fact, cursor) do
      TopicRules.page(rows, cursor, 9_223_372_036_854_775_807)
    end
  end

  defp recovery_candidates(fact, condition_id, :condition) do
    with {:ok, rows} <- Subs.Query.topic_candidates(fact, condition_id - 1) do
      items = Enum.take_while(rows, &(&1.condition_id == condition_id))
      {:ok, %{items: items, next: nil}}
    end
  end

  @doc "复核恢复单项的原 Match 和仍有效的当前话题条件。"
  def recovery_eligibility(
        %Match{topic_evidence: %{"coverage" => "tag_history"}} = match,
        fact,
        domain
      ) do
    recovery_history_eligibility(match, fact, domain)
  end

  def recovery_eligibility(%Match{topic_revision: revision} = match, fact, domain)
      when revision > 1 do
    recovery_history_eligibility(match, fact, domain)
  end

  def recovery_eligibility(match, fact, domain) do
    if original?(match, fact) do
      recheck_membership(match, fact, fn ->
        recheck_source(match, %{
          fact: fact,
          status: :public,
          domain: {:ok, %{fact.community_ref => domain}}
        })
      end)
    else
      {:error, :topic_source_unverified}
    end
  end

  defp recovery_history_eligibility(match, fact, domain) do
    with true <- original_domain?(fact, domain),
         true <- match.topic_evidence["publication_ref"] == fact.occurrence_ref,
         {:ok, registry} <- EventHub.live_registry(:post_subscriptions),
         {:ok, %{eligibility: status}} <- delivery_source(registry, match) do
      {:ok, status}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp original_domain?(fact, domain) do
    domain.post_generation == fact.post_generation and
      domain.post_enabled_from_boundary == fact.post_enabled_from_boundary and
      is_integer(fact.rule_boundary) and fact.rule_boundary <= domain.boundary
  end

  defp claim_source(registry, source_id) do
    case Repo.get(EventHub.Model.Event, source_id) do
      %{type: "subs_post_topic_tags"} ->
        with {:ok, root} <- EventHub.source_event(registry, source_id, :subs_post_topic_tags, 1),
             {:ok, history} <- Subs.TopicHistory.load(registry, root.payload.publication_ref),
             {:ok, entries} <- Subs.TopicTagHistory.load(registry, history),
             true <- Enum.any?(entries, &(&1.event_id == source_id)) do
          {:ok, root, candidate_fact_from_entries(history, entries)}
        else
          _ -> {:error, :topic_source_unverified}
        end

      %{type: "subs_post_topic_selection"} ->
        with {:ok, root} <-
               EventHub.source_event(registry, source_id, :subs_post_topic_selection, 1),
             {:ok, history} <- Subs.TopicHistory.load(registry, root.payload.publication_ref),
             true <-
               Enum.any?(
                 history,
                 &(&1.root.id == source_id or
                     (&1.revision == 1 and &1.fact.selection_ref == root.payload.selection_ref))
               ) do
          {:ok, root, candidate_fact(registry, history)}
        else
          {:error, _} = error -> error
          _ -> {:error, :topic_source_unverified}
        end

      _ ->
        with {:ok, root, fact, _, _} <- locked_publication(source_id, :scan) do
          {:ok, root, fact}
        end
    end
  end

  defp candidate_fact(registry, history) do
    case Subs.TopicTagHistory.load(registry, history) do
      {:ok, entries} -> candidate_fact_from_entries(history, entries)
      {:error, _} -> Map.put(List.last(history).fact, :topic_history, history)
    end
  end

  defp candidate_fact_from_entries(history, entries) do
    latest = List.last(entries)

    history
    |> List.last()
    |> Map.fetch!(:fact)
    |> Map.put(:rule_boundary, latest.row.rule_boundary)
    |> Map.put(:private_boundary, latest.row.private_boundary)
    |> Map.put(:topic_history, history)
  end

  @doc "在同一锁序中核验首发来源和规则域，供历史版本扫描复用。"
  def locked_publication(source_id, mode) do
    with true <- Subs.Config.topics_enabled?() and Repo.in_transaction?(),
         {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             source_id,
             :post_first_visible,
             1
           ),
         {:ok, fact, domain, continuous?} <- locked_evidence(root, mode) do
      cond do
        continuous? == :terminated -> {:ok, {:terminated, root, fact, domain}}
        original_domain?(fact, domain) -> {:ok, root, fact, domain, continuous?}
        true -> {:error, :topic_source_unverified}
      end
    else
      false -> {:error, :topic_source_unverified}
      {:error, _} = error -> error
    end
  end

  defp locked_evidence(root, :scan) do
    with {:ok, fact, domain} <- PostPublicationScan.locked_source(root) do
      {:ok, fact, domain, true}
    end
  end

  defp locked_evidence(root, :delivery) do
    with {:ok, %{fact: fact, domain: {:ok, domains}} = evidence} <-
           PostPublicationScan.locked_evidence(root),
         {:ok, domain} <- Map.fetch(domains, fact.community_ref) do
      cond do
        evidence.status == :terminated or domain.post_generation != fact.post_generation or
            domain.post_enabled_from_boundary != fact.post_enabled_from_boundary ->
          {:ok, fact, domain, :terminated}

        evidence.status == :public ->
          {:ok, fact, domain, evidence.original_visibility?}

        true ->
          {:error, :topic_source_unverified}
      end
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  @doc "按本人条件变更取有界一页原依据，原交接缺失时保留待查项。"
  def recheck_page(registry, event_id, cursor) do
    with true <- Subs.Config.topics_enabled?() and Repo.in_transaction?(),
         true <- is_nil(cursor) or Ecto.UUID.cast(cursor) == {:ok, cursor},
         {:ok, event} <- recheck_source_event(registry, event_id) do
      load_recheck_page(event.payload, cursor)
    else
      _ -> {:error, :topic_recheck_unverified}
    end
  end

  defp recheck_source_event(registry, id) do
    case Repo.get(EventHub.Model.Event, id) do
      %{type: "subs_match_recheck_scope"} ->
        with {:ok, event} <- EventHub.source_event(registry, id, :subs_match_recheck_scope, 1),
             true <- event.payload.scope_type in ["member", "module", "binding"],
             true <- event.meta.suboperation_ref == event.payload.scope_type,
             true <- event.meta.operation_ref == event.payload.change_ref do
          {:ok, event}
        else
          _ -> {:error, :topic_recheck_unverified}
        end

      _ ->
        with {:ok, event} <-
               EventHub.source_event(registry, id, :subs_post_topic_choice_changed, 1),
             true <- event.meta.suboperation_ref == to_string(event.payload.condition_id) do
          {:ok, event}
        else
          _ -> {:error, :topic_recheck_unverified}
        end
    end
  end

  @doc "核验逐项重查仍属于原本人条件与变更前边界。"
  def recheck_target?(%{publication_ref: _} = scope, match_ref) do
    scope
    |> selection_matches()
    |> where([m], m.match_ref == ^match_ref)
    |> Repo.exists?()
  end

  def recheck_target?(scope, match_ref) do
    scope
    |> scoped_matches()
    |> where([m], m.match_ref == ^match_ref)
    |> Repo.exists?()
  end

  @doc "同一范围的已有理由独立重查，当前失配也须被调度。"
  def existing_rechecks(scope, condition_ids) do
    rows =
      Repo.all(
        from(m in selection_matches(scope),
          left_join: e in EventHub.Model.Event,
          on:
            e.type == "subs_post_topic_matched" and e.payload_version == 1 and
              e.causation_id == m.source_event_id and
              e.suboperation_ref == type(m.match_ref, :string),
          where: m.condition_id in ^condition_ids,
          select: %{match_ref: m.match_ref, event_id: e.id}
        )
      )

    if Enum.all?(rows, &is_binary(&1.event_id)) do
      {:ok, rows}
    else
      {:error, :topic_recheck_unverified}
    end
  end

  defp selection_matches(scope) do
    from(m in Match,
      where: m.authorization_type == :public_post_topic and m.scope_ref == ^scope.scope_ref,
      where: m.target_ref == ^scope.target_ref and m.community_ref == ^scope.community_ref,
      where: m.rule_boundary <= ^scope.boundary,
      where:
        m.occurrence_ref == ^scope.publication_ref or
          fragment("? ->> 'publication_ref'", m.topic_evidence) == ^scope.publication_ref
    )
  end

  defp scoped_matches(%{scope_type: "member", scope_ref: id}) do
    from(m in Match, where: m.authorization_type == :public_post_topic and m.member_id == ^id)
  end

  defp scoped_matches(%{scope_type: "module", scope_ref: ref, generation: generation}) do
    from(m in Match,
      where:
        m.authorization_type == :public_post_topic and
          m.community_ref == ^ref and m.post_generation == ^generation
    )
  end

  defp scoped_matches(%{scope_type: "binding", scope_ref: operation}) do
    from(m in Match,
      join: instance in CMS.Model.BindingInstance,
      on: instance.id == m.scope_ref,
      where:
        m.authorization_type == :public_post_topic and instance.close_operation_ref == ^operation
    )
  end

  defp scoped_matches(scope) do
    from(m in Match,
      where: m.authorization_type == :public_post_topic and m.condition_id == ^scope.condition_id,
      where:
        m.subscription_id == ^scope.subscription_id and m.recipient_id == ^scope.recipient_id,
      where: m.community_ref == ^scope.community_ref and m.rule_boundary < ^scope.boundary
    )
  end

  defp load_recheck_page(scope, cursor) do
    limit = TopicRules.batch_limit()
    first_ref = cursor || "00000000-0000-0000-0000-000000000000"

    rows =
      Repo.all(
        from(m in scoped_matches(scope),
          left_join: e in EventHub.Model.Event,
          on:
            e.type == "subs_post_topic_matched" and e.payload_version == 1 and
              e.causation_id == m.source_event_id and
              e.suboperation_ref == type(m.match_ref, :string),
          where: m.match_ref > ^first_ref,
          order_by: m.match_ref,
          limit: ^(limit + 1),
          select: %{match_ref: m.match_ref, event_id: e.id}
        )
      )

    {page, remaining} = Enum.split(rows, limit)
    next = if remaining != [], do: List.last(page).match_ref
    {:ok, %{items: page, next: next}}
  end

  @doc "从原话题交接重新核验当前收件人、活动期和固定输入。"
  def verify(registry, event_id) do
    case delivery_evidence(registry, event_id) do
      {:ok, %{eligibility: status}} -> {:ok, status}
      {:error, _} -> {:ok, :pending}
    end
  end

  @doc "仅在原来源锁下返回站内交接所需的不可变事实。"
  def delivery_evidence(registry, event_id) do
    with true <- Subs.Config.topics_enabled?() and Repo.in_transaction?(),
         {:ok, event} <- EventHub.source_event(registry, event_id, :subs_post_topic_matched, 1),
         %Match{authorization_type: :public_post_topic} = saved <-
           Repo.get(Match, event.payload.match_ref),
         true <- Subs.TopicEvents.valid_record?(event, saved),
         {:ok, evidence} <- delivery_source(registry, saved) do
      {:ok, evidence}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  @doc "邮件冻结前沿同一原选版交接重新核验资格。"
  def verify_delivery(%Match{authorization_type: :public_post_topic} = saved) do
    with {:ok, registry} <- EventHub.live_registry(:post_subscriptions),
         %EventHub.Model.Event{id: id} <-
           Repo.get_by(EventHub.Model.Event,
             type: "subs_post_topic_matched",
             business_key: Jason.encode!([saved.match_ref])
           ) do
      verify(registry, id)
    else
      _ -> {:ok, :pending}
    end
  end

  defp delivery_source(registry, %{topic_evidence: %{"coverage" => "tag_history"}} = saved) do
    with {:ok, history} when is_list(history) <-
           Subs.TopicHistory.load(registry, saved.topic_evidence["publication_ref"], :delivery),
         {:ok, entries} <- Subs.TopicTagHistory.load(registry, history),
         revision when is_integer(revision) and revision > 1 <-
           saved.topic_evidence["tag_revision"],
         %{row: origin, version: version} <- Enum.at(entries, revision - 1),
         true <- origin.type == "tags" and original?(saved, version.fact),
         true <-
           version.root.id == saved.source_event_id and saved.topic_revision == version.revision,
         true <-
           saved.topic_evidence["actor_id"] == origin.actor_id and
             saved.topic_evidence["tag_digest"] == version.root.payload.tag_digest,
         true <- saved.private_boundary == origin.private_boundary,
         {:ok, status} <-
           recheck_membership(saved, version.fact, fn ->
             with {:ok, rows} <- Subs.Query.topics(saved.community_ref, saved.recipient_id) do
               row = Enum.find(rows, &(&1.condition_id == saved.condition_id))
               recheck_history(saved, row, history)
             end
           end) do
      {:ok,
       %{
         fact: version.fact,
         domain: version.domain,
         match: saved,
         eligibility: status,
         recovery_authorized?: is_integer(hd(history).root.payload[:recovery_deadline]),
         original_visibility?: version.continuous?
       }}
    else
      {:ok, {:terminated, _, fact, domain}} -> terminated_tag(registry, saved, fact, domain)
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp delivery_source(registry, %{topic_evidence: %{"coverage" => "selection_history"}} = saved) do
    with {:ok, history} when is_list(history) <-
           Subs.TopicHistory.load(registry, saved.topic_evidence["publication_ref"], :delivery),
         %{fact: fact, domain: domain} = origin <- Enum.at(history, saved.topic_revision - 1),
         true <- original?(saved, fact) and origin.root.id == saved.source_event_id,
         {:ok, status} <-
           recheck_membership(saved, fact, fn ->
             with {:ok, rows} <- Subs.Query.topics(saved.community_ref, saved.recipient_id) do
               row = Enum.find(rows, &(&1.condition_id == saved.condition_id))
               recheck_history(saved, row, history)
             end
           end) do
      {:ok,
       %{
         fact: fact,
         domain: domain,
         match: saved,
         eligibility: status,
         recovery_authorized?: is_integer(hd(history).root.payload[:recovery_deadline]),
         original_visibility?: origin.continuous?
       }}
    else
      {:ok, {:terminated, publication, fact, domain}} ->
        with {:ok, origin} <-
               Subs.TopicHistory.terminated_origin(registry, publication, fact, domain, saved),
             true <- original?(saved, origin.fact) and origin.root.id == saved.source_event_id do
          {:ok,
           %{
             fact: origin.fact,
             domain: domain,
             match: saved,
             eligibility: :terminated,
             original_visibility?: false,
             recovery_authorized?: false
           }}
        else
          _ -> {:error, :topic_source_unverified}
        end

      _ ->
        {:error, :topic_source_unverified}
    end
  end

  defp delivery_source(_, saved) do
    with {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             saved.source_event_id,
             :post_first_visible,
             1
           ),
         {:ok, %{fact: fact} = evidence} <- PostPublicationScan.locked_evidence(root),
         true <- original?(saved, fact),
         {:ok, status} <-
           recheck_membership(saved, fact, fn -> recheck_source(saved, evidence) end) do
      {:ok,
       %{
         fact: fact,
         domain: delivery_domain(evidence, saved.community_ref),
         recovery_authorized?: is_integer(root.payload[:recovery_deadline]),
         match: saved,
         eligibility: status,
         original_visibility?: evidence.original_visibility?
       }}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp terminated_tag(registry, saved, fact, domain) do
    with {:ok, event} <-
           EventHub.source_event(registry, saved.source_event_id, :subs_post_topic_tags, 1),
         payload = event.payload,
         true <-
           payload.publication_ref == fact.occurrence_ref and
             payload.scope_ref == fact.scope_ref and payload.target_ref == fact.target_ref and
             payload.community_ref == fact.community_ref and
             payload.post_generation == fact.post_generation,
         true <-
           payload.revision == saved.topic_evidence["tag_revision"] and
             payload.tag_digest == saved.topic_evidence["tag_digest"] and
             payload.actor_id == saved.topic_evidence["actor_id"],
         true <- event.meta.suboperation_ref == to_string(fact.scope_ref),
         true <-
           payload[:private_boundary] == saved.private_boundary and
             is_nil(saved.private_boundary) == is_nil(saved.member_id),
         source =
           Map.merge(fact, %{
             occurrence_ref: event.id,
             operation_ref: event.meta.operation_ref,
             occurred_at: event.meta.occurred_at,
             selection_ref: payload.selection_ref,
             rule_boundary: payload.boundary,
             private_boundary: payload[:private_boundary],
             author_id: payload.actor_id
           }),
         true <- original?(saved, source) do
      {:ok,
       %{
         fact: source,
         domain: domain,
         match: saved,
         eligibility: :terminated,
         recovery_authorized?: false,
         original_visibility?: false
       }}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp recheck_membership(saved, fact, check) do
    case Subs.TopicMembership.status(saved, fact) do
      :eligible -> check.()
      :revoked -> {:ok, :terminated}
    end
  end

  defp recheck_history(_, nil, _), do: {:ok, :terminated}

  defp recheck_history(saved, row, history) do
    cond do
      TopicRules.field_status(row.topic_query) == :retired ->
        {:ok, :terminated}

      Map.get(row, :member_id) != Map.get(saved, :member_id) ->
        {:ok, :terminated}

      row.subscription_id != saved.subscription_id or row.active_period != saved.active_period or
        row.channel_generation != saved.channel_generation or
          row.channel_start != saved.channel_start ->
        {:ok, :terminated}

      row.paused ->
        {:ok, :suspended}

      row.condition_start != saved.condition_start ->
        {:ok, :terminated}

      Subs.TopicTagHistory.supported?(row.topic_query) ->
        recheck_tags(saved, Map.put(row, :recipient_id, row.recipient), history)

      true ->
        row = Map.put(row, :recipient_id, row.recipient)

        with {:ok, results} <- match_original_selection(%{topic_history: history}, [row]) do
          key = to_string(row.condition_id)
          original = Enum.at(results, saved.topic_revision - 1)

          case original do
            {_, %{^key => {:ok, {:matched, proof}}}} ->
              if proof.condition_digest == saved.topic_evidence["condition_digest"] and
                   proof[:body_hash] == saved.topic_evidence["body_hash"] do
                history_status(row, results, key)
              else
                {:ok, :pending}
              end

            _ ->
              {:ok, :pending}
          end
        end
    end
  end

  @doc "只读核验已校验原事件的标签理由，不进入投递锁序。"
  def read_tag_eligibility(saved, current, %{status: :public, fact: fact}) do
    row = %{
      recipient_id: saved.recipient_id,
      member_id: saved.member_id,
      condition_id: saved.condition_id,
      condition_start: current.condition_start,
      channel_start: saved.channel_start,
      topic_digest: current.topic_digest,
      topic_semantics: current.semantics,
      topic_query: current.topic_query
    }

    if TopicRules.field_status(row.topic_query) == :retired do
      {:ok, :terminated}
    else
      with {:ok, registry} <- EventHub.live_registry(:post_subscriptions),
           {:ok, history} <- Subs.TopicHistory.read(registry, fact, current.boundary) do
        recheck_tags(saved, row, history)
      else
        _ -> {:ok, :pending}
      end
    end
  end

  def read_tag_eligibility(_, _, _), do: {:ok, :pending}

  defp recheck_tags(saved, row, history) do
    with {:ok, registry} <- EventHub.live_registry(:post_subscriptions),
         {:ok, results} <- match_original_selection(%{topic_history: history}, [row]),
         {:ok, decision, proof} <- tag_decision(registry, row, results),
         true <- proof.condition_digest == saved.topic_evidence["condition_digest"] do
      case decision do
        %{row: origin, version: version} ->
          if origin.revision == saved.topic_evidence["tag_revision"] and
               saved.topic_evidence["body_hash"] == proof[:body_hash] and
               version.root.id == saved.source_event_id do
            {:ok, :eligible}
          else
            {:ok, :suspended}
          end

        :skip ->
          {:ok, :suspended}

        :pending ->
          {:ok, :pending}
      end
    else
      _ -> {:ok, :pending}
    end
  end

  defp history_status(row, versions, key) do
    {current, results} = List.last(versions)

    case results[key] do
      {:ok, {outcome, proof}} when outcome in [:matched, :not_matched] ->
        if coverage(row, proof, Map.merge(current.fact, current.versions)) == :verified do
          {:ok, if(outcome == :matched, do: :eligible, else: :suspended)}
        else
          {:ok, :pending}
        end

      _ ->
        {:ok, :pending}
    end
  end

  defp delivery_domain(%{domain: {:ok, domains}}, ref), do: Map.get(domains, ref)
  defp delivery_domain(_, _), do: nil

  defp recheck_source(_, %{status: :terminated}), do: {:ok, :terminated}

  defp recheck_source(saved, %{status: status, fact: fact, domain: {:ok, domains}})
       when status in [:public, :unavailable] do
    with {:ok, domain} <- Map.fetch(domains, saved.community_ref),
         {:ok, rows} <- Subs.Query.topics(saved.community_ref, saved.recipient_id) do
      row = Enum.find(rows, &(&1.condition_id == saved.condition_id))
      recheck(saved, fact, domain, row, status)
    else
      _ -> {:ok, :pending}
    end
  end

  defp recheck_source(_, _), do: {:ok, :pending}

  defp original?(saved, fact) do
    keys = [
      :community_ref,
      :target_ref,
      :scope_ref,
      :occurrence_ref,
      :selection_ref,
      :operation_ref,
      :rule_boundary,
      :post_generation,
      :occurred_at
    ]

    Map.take(saved, keys) == Map.take(fact, keys)
  end

  defp recheck(saved, fact, domain, row, status) do
    cond do
      is_nil(row) or domain.post_generation != saved.post_generation or
          domain.post_enabled_from_boundary != saved.post_enabled_from_boundary ->
        {:ok, :terminated}

      Map.get(row, :member_id) != Map.get(saved, :member_id) ->
        {:ok, :terminated}

      row.subscription_id != saved.subscription_id or row.active_period != saved.active_period or
        row.channel_generation != saved.channel_generation or
          row.channel_start != saved.channel_start ->
        {:ok, :terminated}

      TopicRules.field_status(row.topic_query) == :retired ->
        {:ok, :terminated}

      row.paused ->
        {:ok, :suspended}

      row.condition_start != saved.condition_start ->
        {:ok, :terminated}

      status == :public and uninterrupted_selection?(saved.occurrence_ref) ->
        recheck_match(saved, fact, row)

      true ->
        {:ok, :pending}
    end
  end

  @doc "按原 P1 的发布操作取得选版历史，缺原发布记录时不提供证明。"
  def selection_history_query do
    later_publishes =
      from(e in ArticleEvent,
        where:
          e.article_id == parent_as(:origin_selection).article_id and e.type == :publish and
            e.sequence > parent_as(:origin_selection).sequence
      )

    from(publication in PostPublication,
      join: selection in ArticleEvent,
      as: :origin_selection,
      on:
        selection.article_id == publication.target_ref and selection.type == :publish and
          selection.operation_ref == publication.selection_operation_ref and
          selection.after_snapshot_id == publication.selection_ref and
          selection.source_community_id == publication.community_id,
      select: %{
        occurrence_ref: publication.occurrence_ref,
        republished: exists(subquery(later_publishes))
      }
    )
  end

  defp uninterrupted_selection?(occurrence_ref) do
    history =
      from(proof in subquery(selection_history_query()),
        where: proof.occurrence_ref == ^occurrence_ref,
        select: proof.republished
      )

    Repo.one(history) == false
  end

  defp recheck_match(saved, fact, row) do
    key = to_string(row.condition_id)
    row = Map.put(row, :recipient_id, row.recipient)

    case match(fact, [row]) do
      {:ok, %{^key => {:ok, {:matched, proof}}}} ->
        if coverage(row, proof, fact) == :verified and
             proof.condition_digest == saved.topic_evidence["condition_digest"] do
          {:ok, :eligible}
        else
          {:ok, :pending}
        end

      {:ok, %{^key => {:ok, {:not_matched, proof}}}} ->
        if coverage(row, proof, fact) == :verified do
          {:ok, :suspended}
        else
          {:ok, :pending}
        end

      _ ->
        {:ok, :pending}
    end
  end

  defp match_original_selection(%{topic_history: history}, rows) do
    Enum.reduce_while(history, {:ok, []}, fn version, {:ok, acc} ->
      fact = Map.merge(version.fact, version.versions)

      case match(fact, rows) do
        {:ok, results} -> {:cont, {:ok, [{version, results} | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, versions} -> {:ok, Enum.reverse(versions)}
      error -> error
    end
  end

  defp match_original_selection(fact, rows) do
    if uninterrupted_selection?(fact.occurrence_ref) do
      match(fact, rows)
    else
      {:ok, %{}}
    end
  end

  defp match(_, []), do: {:ok, %{}}

  defp match(fact, rows) do
    resource = %{
      type: :article,
      thread: :post,
      article_id: fact.target_ref,
      scope_ref: fact.scope_ref,
      community_ref: fact.community_ref,
      snapshot_id: fact.selection_ref
    }

    resource =
      Map.merge(
        resource,
        Map.take(fact, [
          :article_revision,
          :binding_revision,
          :resource_revision,
          :community_id,
          :private_boundary
        ])
      )

    ctx = %Search.Ctx{
      registry: %{},
      entry: :match,
      purpose: :subscription_match,
      actor: nil,
      communities: [fact.community_ref],
      anchor: fact.occurred_at
    }

    candidates =
      Enum.map(rows, fn row ->
        %{
          key: to_string(row.condition_id),
          actor: row.recipient_id,
          query: row.topic_query,
          member_id: Map.get(row, :member_id)
        }
      end)

    Search.batch_match(resource, candidates, ctx)
  end

  defp save(registry, _, %{topic_history: _}, rows, versions) do
    Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, acc} ->
      case claim_history(registry, row, versions) do
        {:ok, result} -> {:cont, {:ok, Map.put(acc, row.condition_id, result)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp save(registry, root, fact, rows, results) do
    Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, acc} ->
      case decide(fact, row, results[to_string(row.condition_id)]) do
        {:ok, %{identity: _}} ->
          {:ok, {:matched, proof}} = results[to_string(row.condition_id)]

          case persist(registry, root, fact, row, proof) do
            {:ok, saved} -> {:cont, {:ok, Map.put(acc, row.condition_id, saved)}}
            {:error, _} = error -> {:halt, error}
          end

        {:ok, status} ->
          {:cont, {:ok, Map.put(acc, row.condition_id, status)}}
      end
    end)
  end

  defp claim_history(registry, row, versions) do
    if Subs.TopicTagHistory.supported?(row.topic_query) do
      claim_tag_history(registry, row, versions)
    else
      claim_selection_history(registry, row, versions)
    end
  end

  defp claim_tag_history(registry, row, versions) do
    with {:ok, decision, proof} <- tag_decision(registry, row, versions) do
      case decision do
        %{row: origin, version: version} ->
          fact =
            Map.put(
              version.fact,
              :topic_version,
              Map.put(version, :tag_revision, origin.revision)
            )

          persist(registry, version.root, fact, row, proof)

        status ->
          {:ok, status}
      end
    else
      _ -> {:ok, :pending}
    end
  end

  defp tag_decision(registry, row, versions) do
    history = Enum.map(versions, &elem(&1, 0))
    {current, results} = List.last(versions)
    fact = Map.merge(current.fact, current.versions)

    with {:ok, {_, proof} = result} <- results[to_string(row.condition_id)],
         true <- valid_proof?(row, proof, fact) and version_covered?(row, proof, fact),
         true <- TopicRules.field_status(row.topic_query) == :available,
         {:ok, entries} <- Subs.TopicTagHistory.load(registry, history),
         {:ok, bodies} <- body_history(row, history),
         {:ok, decision} <- Subs.TopicTagHistory.decide(row, entries, result, bodies) do
      {:ok, decision, origin_proof(decision, proof, bodies)}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp body_history(%{topic_query: %{"text" => text}} = row, history) when text != "" do
    query = Subs.TopicTagHistory.body_query(row.topic_query)

    community = hd(history).fact.community_ref

    with {:ok, canonical} <- TopicRules.validate(query, community, row.recipient_id),
         body = %{row | topic_query: query, topic_digest: :crypto.hash(:sha256, canonical)},
         {:ok, results} <- match_original_selection(%{topic_history: history}, [body]) do
      proofs =
        Map.new(results, fn {version, candidates} ->
          fact = Map.merge(version.fact, version.versions)
          result = candidates[to_string(row.condition_id)]

          case result do
            {:ok, {status, proof}} when status in [:matched, :not_matched] ->
              if coverage(body, proof, fact) == :verified do
                {version.revision, {status, proof}}
              else
                {version.revision, :unverified}
              end

            _ ->
              {version.revision, :unverified}
          end
        end)

      {:ok, proofs}
    end
  end

  defp body_history(_, _), do: {:ok, %{}}

  defp origin_proof(%{version: version}, proof, bodies) do
    case bodies[version.revision] do
      {:matched, origin} -> Map.put(proof, :body_hash, origin.body_hash)
      _ -> Map.delete(proof, :body_hash)
    end
  end

  defp origin_proof(_, proof, _), do: proof

  defp claim_selection_history(registry, row, versions) do
    key = to_string(row.condition_id)

    history =
      Enum.map(versions, fn {version, results} ->
        case results[key] do
          {:ok, {outcome, proof}} ->
            {version, outcome, coverage(row, proof, Map.merge(version.fact, version.versions))}

          {:ok, :inaccessible} ->
            # 新成员不读取加入前的原文。已核验的成员断点截断连续后缀。
            if Subs.TopicMembership.status(row, version.fact) == :revoked do
              {version, :not_matched, :verified}
            else
              {version, :not_ready, :unverified}
            end

          _ ->
            {version, :not_ready, :unverified}
        end
      end)

    case Subs.TopicHistory.decide(row, history) do
      {:ok, %{display: {_, _, _, occurrence, _}}} ->
        {version, results} =
          Enum.find(versions, fn {v, _} -> v.fact.occurrence_ref == occurrence end)

        {:ok, {:matched, proof}} = results[key]

        persist(
          registry,
          version.root,
          Map.put(version.fact, :topic_version, version),
          row,
          proof
        )

      result ->
        result
    end
  end

  defp decide(fact, row, {:ok, {outcome, proof}}) do
    rule = %{
      authorization: :eligible,
      field_status: TopicRules.field_status(row.topic_query),
      community: fact.community_ref,
      recipient: row.recipient_id,
      condition: row.condition_id,
      scope: fact.scope_ref,
      period: row.active_period,
      start: row.condition_start,
      inbox_start: row.channel_start
    }

    current = %{
      authorization: Subs.TopicMembership.status(row, fact),
      community: proof.community_ref,
      recipient: proof.recipient_id,
      condition: row.condition_id,
      scope: fact.scope_ref,
      target: fact.target_ref,
      period: row.active_period,
      boundary: fact.rule_boundary,
      author: fact.author_id,
      occurrence: fact.occurrence_ref,
      occurred_at: fact.occurred_at,
      revision: 1,
      trigger?: true,
      outcome: outcome,
      coverage: coverage(row, proof, fact)
    }

    TopicRules.decide(rule, current, [current])
  end

  defp decide(_, _, _), do: {:ok, :pending}

  defp coverage(row, proof, fact) do
    if valid_proof?(row, proof, fact) and TopicRules.selection_covered?(row.topic_query) and
         version_covered?(row, proof, fact) do
      :verified
    else
      :unverified
    end
  end

  defp valid_proof?(row, proof, fact) do
    with {:ok, canonical} <-
           TopicRules.validate(row.topic_query, fact.community_ref, row.recipient_id),
         true <- :crypto.hash(:sha256, canonical) == row.topic_digest,
         true <- proof.resource_key == {:article, :post, fact.target_ref, fact.scope_ref},
         true <-
           proof.recipient_id == row.recipient_id and proof.community_ref == fact.community_ref,
         true <- proof.snapshot_id == fact.selection_ref and proof.anchor == fact.occurred_at,
         true <- row.topic_semantics == proof.matching_semantics_version do
      true
    else
      _ -> false
    end
  end

  defp version_covered?(row, proof, %{private_boundary: boundary} = fact)
       when is_integer(boundary) do
    proof[:source] == :private_snapshot and proof[:member_id] == row.member_id and
      proof[:private_boundary] == boundary and revisions_covered?(proof, fact) and
      proof.index_watermark == fact.article_revision
  end

  defp version_covered?(%{topic_query: %{"text" => text}}, proof, fact) when text != "" do
    proof[:source] != :private_snapshot and revisions_covered?(proof, fact) and
      proof.index_watermark >= fact.article_revision
  end

  defp version_covered?(_, proof, _), do: proof[:source] != :private_snapshot

  defp revisions_covered?(proof, fact) do
    keys = [:article_revision, :binding_revision, :resource_revision]

    Map.has_key?(fact, :article_revision) and Map.take(proof, keys) == Map.take(fact, keys) and
      is_binary(proof[:body_hash]) and is_integer(proof[:index_watermark])
  end

  defp persist(registry, root, fact, row, proof) do
    attrs = %{
      match_ref: Ecto.UUID.generate(),
      community_ref: fact.community_ref,
      recipient_id: row.recipient_id,
      subscription_id: row.subscription_id,
      condition_id: row.condition_id,
      condition_option_type: :post_topic,
      authorization_type: :public_post_topic,
      resource_scope_ref: 0,
      scope_ref: fact.scope_ref,
      target_ref: fact.target_ref,
      occurrence_ref: fact.occurrence_ref,
      selection_ref: fact.selection_ref,
      source_event_id: root.id,
      operation_ref: fact.operation_ref,
      occurred_at: fact.occurred_at,
      rule_boundary: fact.rule_boundary,
      post_generation: fact.post_generation,
      post_enabled_from_boundary: fact.post_enabled_from_boundary,
      active_period: row.active_period,
      channel_generation: row.channel_generation,
      condition_start: row.condition_start,
      channel_start: row.channel_start,
      subscription_revision: row.subscription_revision,
      topic_snapshot_id: proof.snapshot_id,
      topic_revision: 1,
      topic_evidence: %{
        "condition_digest" => proof.condition_digest,
        "semantics" => proof.matching_semantics_version,
        "scope_ref" => fact.scope_ref,
        "authority" => "public_post",
        "coverage" => "first_publication"
      }
    }

    attrs =
      case Map.get(fact, :topic_version) do
        nil ->
          attrs

        version ->
          evidence =
            Map.merge(attrs.topic_evidence, %{
              "publication_ref" => version.publication_ref,
              "coverage" => "selection_history",
              "versions" =>
                Map.new(version.versions, fn {key, value} -> {to_string(key), value} end),
              "body_hash" => proof[:body_hash]
            })

          evidence =
            if proof[:source] == :private_snapshot do
              Map.put(evidence, "source", "private_snapshot")
            else
              evidence
            end

          evidence =
            case Map.get(version, :tag_revision) do
              nil -> evidence
              revision -> Map.put(evidence, "tag_revision", revision)
            end

          evidence =
            if version.root.type == :subs_post_topic_tags do
              Map.merge(evidence, %{
                "coverage" => "tag_history",
                "actor_id" => version.root.payload.actor_id,
                "tag_digest" => version.root.payload.tag_digest
              })
            else
              evidence
            end

          %{
            attrs
            | topic_revision: version.revision,
              topic_snapshot_id: fact.selection_ref,
              topic_evidence: evidence
          }
      end

    attrs = Subs.TopicMembership.attach(attrs, row, fact)

    case Repo.insert_all(Match, [attrs], on_conflict: :nothing, returning: true) do
      {1, [saved]} ->
        with {:ok, _} <- Subs.EmailAuthorization.freeze(saved) do
          Subs.TopicEvents.publish(registry, saved)
        end

      {0, []} ->
        existing(attrs)
    end
  end

  defp existing(attrs) do
    query =
      from(m in Match,
        where:
          m.condition_id == ^attrs.condition_id and m.scope_ref == ^attrs.scope_ref and
            m.target_ref == ^attrs.target_ref and m.authorization_type == :public_post_topic
      )

    case Repo.one(query) do
      %Match{} = saved ->
        keys = Map.keys(attrs) -- [:match_ref, :subscription_revision]

        cond do
          Map.take(saved, keys) == Map.take(attrs, keys) ->
            {:ok, saved}

          same_publication?(saved, attrs, keys) ->
            {:ok, saved}

          attrs.topic_evidence["coverage"] in ["selection_history", "tag_history"] and
            saved.recipient_id == attrs.recipient_id and
              saved.subscription_id == attrs.subscription_id ->
            {:ok, :skip}

          true ->
            {:error, :match_conflict}
        end

      nil ->
        {:error, :match_conflict}
    end
  end

  # 恢复仍按原 P1 核对。正式选版已冻结的三修订保留在原记录中。
  defp same_publication?(saved, attrs, keys) do
    original = saved.topic_evidence
    incoming = attrs.topic_evidence
    proof = ~w(condition_digest semantics scope_ref authority)
    fields = keys -- [:topic_evidence]

    saved.topic_revision == 1 and attrs.topic_revision == 1 and
      original["coverage"] == "selection_history" and incoming["coverage"] == "first_publication" and
      original["publication_ref"] == attrs.occurrence_ref and
      Map.take(original, proof) == Map.take(incoming, proof) and
      Map.take(saved, fields) == Map.take(attrs, fields)
  end
end
