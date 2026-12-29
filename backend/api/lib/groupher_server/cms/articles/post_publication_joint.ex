defmodule GroupherServer.CMS.Articles.PostPublicationJoint do
  @moduledoc """
  受控公开 Post 首发事务接线。

      社区准入 -> 域锁 -> 真实首发、选版与提及 -> P1、R 与来源事件
  """

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.{MutationLock, PostDirectEvents, PostPublications}
  alias CMS.Model.{ArticleEvent, BindingInstance, Community, PostPublication}
  alias CMS.SearchArtiments.RevisionHistory
  alias EventHub.Meta

  @doc "在 Gate 取得文章锁前冻结全部已知社区的规则边界。"
  def prepare(:post, article_ids, community_id) do
    entries = if is_nil(community_id), do: [], else: [community_id]

    if Subs.publication_enabled?() do
      with {:ok, plan} <- MutationLock.lock_community_plan(article_ids, entries),
           ids = Enum.uniq(entries ++ Enum.map(plan.binding_ids, &elem(&1, 1))),
           refs = Repo.all(from(c in Community, where: c.id in ^ids, select: c.ref)),
           {:ok, domains} <- Subs.available_boundaries_in_transaction(refs) do
        {:ok, %{plan: plan, domains: domains}}
      end
    else
      {:ok, :disabled}
    end
  end

  def prepare(_, _, _), do: {:ok, :disabled}

  @doc "仅为真实审核结果或人工决定准备隔离首发的锁计划。"
  def prepare_review(article_id, entries) do
    if Subs.publication_enabled?() do
      case GroupherServer.Repo.get(CMS.Model.Article, article_id) do
        %{thread: :post} -> prepare(:post, [article_id], List.first(entries))
        _ -> {:ok, :disabled}
      end
    else
      {:ok, :disabled}
    end
  end

  @doc "审核完成后在原事务内挂接首次公开证据。"
  def finish_review(
        %{publication: %{plan: plan, domains: domains}, target: target},
        operation_ref
      ) do
    with {:ok, :pass} <- CMS.Articles.MutationLock.verify_community_plan(plan),
         {:ok, fact} <-
           PostPublications.release_review_in_transaction(target.id, operation_ref, domains) do
      case fact do
        :unavailable -> {:ok, :unavailable}
        fact -> attach_source(fact)
      end
    end
  end

  def finish_review(
        %{publication: :disabled, type: :article, target: %{thread: :post, id: id}},
        operation
      ) do
    CMS.Articles.FirstMention.release_review(id, operation)
  end

  def finish_review(_, _), do: {:ok, :disabled}

  @doc "返回启动时装配的 Post 站内路由，测试可显式使用联合夹具。"
  def registry! do
    case EventHub.live_registry(:post_subscriptions) do
      {:ok, registry} -> registry
      {:error, :event_hub_disabled} -> closed_registry!()
    end
  end

  if Application.compile_env(:groupher_server, :env) == :test do
    defp closed_registry! do
      EventHub.assemble_fixture!(
        [
          CMS.Articles.PostPublicationEvents,
          PostDirectEvents,
          Subs.MatchEvents,
          Subs.MatchRechecks
        ],
        [
          subs_post_publication: :runner,
          isolated_post_direct: :runner,
          isolated_subs_inbox: :runner,
          isolated_subs_recheck: :runner
        ],
        [],
        [],
        %{instance: "meh-07", build: "joint-v1"}
      )
    end
  else
    defp closed_registry!, do: raise(ArgumentError, "Post subscription delivery is disabled")
  end

  @doc "停流后仍按同一事件合同和路由核对原首发读证据。"
  def verify_source(record), do: EventHub.verify_post_subscription_source(record)

  @doc "原 P1 接管时只捕获关系，省去旧提及传输。"
  def mention_capture_mode(:post, true), do: :deferred

  def mention_capture_mode(_, _), do: :direct

  @doc "按来源事件校验原事实和匿名当前状态，返回 08 所需的因果身份。"
  def source(source_event_id) do
    with true <- Subs.publication_enabled?(),
         {:ok, event} <-
           EventHub.source_event(registry!(), source_event_id, :post_first_visible, 1),
         %{occurrence_ref: ref} <- event.payload,
         {:ok, info} <- PostPublications.verify([ref]),
         %{^ref => %{status: :public, fact: fact}} <- info,
         true <-
           Map.delete(event.payload, :recovery_deadline) == PostPublications.source_fields(fact),
         true <- event.meta == meta(fact) do
      {:ok, %{fact: fact, source_event_id: event.id}}
    else
      _ -> {:error, :post_publication_source_unverified}
    end
  end

  @doc "在真实发布历史和标签成功后，原事务内固定证据及定向来源。"
  def finish(
        :disabled,
        %{first_publish?: true, first_direct_mention?: true, binding: %{thread: :post} = binding},
        operation
      ) do
    CMS.Articles.FirstMention.capture(binding, operation)
  end

  def finish(:disabled, _, _), do: {:ok, :disabled}

  def finish(_, %{first_publish?: false}, _), do: {:ok, :republish}

  def finish(%{plan: plan, domains: domains}, %{binding: binding}, operation_ref) do
    with {:ok, :pass} <- CMS.Articles.MutationLock.verify_community_plan(plan),
         {:ok, fact} <-
           PostPublications.record_visible_in_transaction(binding, operation_ref, domains) do
      case fact do
        :unavailable -> PostPublications.defer_review_in_transaction(binding, operation_ref)
        fact -> attach_source(fact)
      end
    end
  end

  @doc "审核解除首次建立 P1 后，按原发布操作取回选版，使用审核后的搜索修订。"
  def selection_after_review(
        %{publication: %{plan: plan, domains: domains}},
        %{fact: %PostPublication{post_generation: generation} = fact}
      )
      when is_integer(generation) do
    with_topic_source(plan, fn source ->
      case Repo.get_by(ArticleEvent,
             article_id: fact.target_ref,
             type: :publish,
             operation_ref: fact.selection_operation_ref,
             after_snapshot_id: fact.selection_ref,
             source_community_id: fact.community_id
           ) do
        %ArticleEvent{} = selection -> register_selections([fact], source, selection, domains)
        nil -> {:error, :topic_source_unverified}
      end
    end)
  end

  def selection_after_review(_, _), do: {:ok, :unchanged}

  @doc "选版及搜索修订提交前，为原 P1 的每个有效范围登记同一版话题来源。"
  def selection_changed(:disabled, _), do: {:ok, :disabled}
  def selection_changed(_, :unchanged), do: {:ok, :unchanged}

  def selection_changed(
        %{plan: plan, domains: domains},
        %ArticleEvent{type: :publish} = selection
      ) do
    with_topic_source(plan, fn source -> capture_selections(source, selection, domains) end)
  end

  defp with_topic_source(plan, register) do
    case EventHub.live_registry(:post_subscriptions) do
      {:ok, %{post_topics: true, scopes: scopes} = registry} ->
        if :search in scopes do
          with {:ok, :pass} <- MutationLock.verify_community_plan(plan),
               %{version: 1, module: source, listeners: [:controlled_topic_scan]} <-
                 registry.events[:subs_post_topic_selection] do
            register.(source)
          else
            {:error, _} = error -> error
            _ -> {:error, :topic_source_unverified}
          end
        else
          {:ok, :disabled}
        end

      {:ok, _} ->
        {:ok, :disabled}

      {:error, :event_hub_disabled} ->
        {:ok, :disabled}

      {:error, _} = error ->
        error
    end
  end

  defp capture_selections(source, selection, domains) do
    facts =
      Repo.all(
        from(f in PostPublication,
          join: i in BindingInstance,
          on:
            i.id == f.scope_ref and i.article_id == f.target_ref and
              i.community_ref == f.community_ref and
              i.physical_binding_id == f.physical_binding_id,
          where:
            f.target_ref == ^selection.article_id and is_nil(i.closed_at) and
              not is_nil(f.post_generation),
          order_by: f.scope_ref
        )
      )

    register_selections(facts, source, selection, domains)
  end

  defp register_selections([], _, _, _), do: {:ok, :no_publication}

  defp register_selections(facts, source, selection, domains) do
    keys = Enum.map(facts, &{:article, :post, &1.target_ref, &1.scope_ref})

    with true <- Enum.all?(facts, &Map.has_key?(domains, &1.community_ref)),
         {:ok, revisions} <- RevisionHistory.current_in_transaction(keys) do
      Enum.zip(facts, revisions)
      |> Enum.reduce_while({:ok, :registered}, fn {fact, revision}, result ->
        with {:ok, boundary} <- selection_boundary(fact, selection),
             revision = Map.put(revision, :private_boundary, boundary),
             {:ok, event} <-
               source.selection_changed_in_transaction(
                 fact,
                 selection,
                 selection.operation_ref,
                 revision
               ),
             {:ok, _} <- CMS.Articles.Tags.MatchFacts.selection(fact, selection, event) do
          {:cont, result}
        else
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      false -> {:error, :topic_source_unverified}
      {:error, _} = error -> error
    end
  end

  defp selection_boundary(%{selection_operation_ref: operation} = fact, %{
         operation_ref: operation
       }) do
    {:ok, fact.private_boundary}
  end

  defp selection_boundary(fact, _) do
    CMS.Communities.PrivateMembers.boundary_in_transaction(fact.community_id)
  end

  defp attach_source(fact) do
    scope = %{
      binding_id: fact.physical_binding_id,
      instance_id: fact.scope_ref,
      community_id: fact.community_id
    }

    key = {:post, fact.target_ref, scope, fact.selection_ref}

    mention_fact =
      Map.merge(Map.from_struct(fact), %{
        target_type: :post,
        scope_type: :binding,
        occurrence_type: :publication
      })

    with {:ok, receipts} <- CMS.Mentions.attach_occurrence_in_transaction(key, mention_fact),
         {:ok, _} <-
           GroupherServer.Messaging.capture_direct_mention_proofs_in_transaction(fact, receipts),
         registry = registry!(),
         {:ok, payload} <- publication_payload(fact, registry),
         {:ok, event} <-
           EventHub.persist(
             registry,
             :post_first_visible,
             1,
             payload,
             meta(fact)
           ),
         {:ok, _} <- PostDirectEvents.register(event, receipts) do
      {:ok, %{fact: fact, source_event_id: event.id}}
    end
  end

  defp publication_payload(fact, %{post_recovery_seconds: seconds}) when is_integer(seconds) do
    deadline = DateTime.to_unix(fact.occurred_at) + seconds

    case DateTime.from_unix(deadline) do
      {:ok, _} ->
        {:ok, Map.put(PostPublications.source_fields(fact), :recovery_deadline, deadline)}

      {:error, _} ->
        {:error, :invalid_post_recovery_deadline}
    end
  end

  defp publication_payload(fact, _), do: {:ok, PostPublications.source_fields(fact)}

  defp meta(fact) do
    %Meta{
      operation_ref: fact.operation_ref,
      suboperation_ref: fact.suboperation_ref,
      occurred_at: fact.occurred_at
    }
  end
end
