defmodule GroupherServer.CMS.Articles.PostPublicationJoint do
  @moduledoc """
  仅在测试构建显式启用的首发事务接线。

      社区准入 -> 域锁 -> 真实首发、选版与提及 -> P1、R 与来源事件
  """

  alias GroupherServer.{CMS, EventHub, Subs}
  alias CMS.Articles.{PostDirectEvents, PostPublicationEvents, PostPublications}
  alias EventHub.Meta

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @payload [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]

  @doc "在 Gate 取得文章锁前冻结全部已知社区的规则边界。"
  if @test_build do
    import Ecto.Query

    alias GroupherServer.Repo
    alias CMS.Articles.MutationLock
    alias CMS.Model.Community

    def prepare(:post, article_ids, community_id) do
      entries = if is_nil(community_id), do: [], else: [community_id]

      if Application.get_env(:groupher_server, :post_publication_joint, false) do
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
  end

  def prepare(_, _, _), do: {:ok, :disabled}

  @doc "仅为真实审核结果或人工决定准备隔离首发的锁计划。"
  if @test_build do
    def prepare_review(article_id, entries) do
      if Application.get_env(:groupher_server, :post_publication_joint, false) do
        case GroupherServer.Repo.get(CMS.Model.Article, article_id) do
          %{thread: :post} -> prepare(:post, [article_id], List.first(entries))
          _ -> {:ok, :disabled}
        end
      else
        {:ok, :disabled}
      end
    end
  else
    def prepare_review(_, _), do: {:ok, :disabled}
  end

  @doc "审核完成后在原事务内挂接首次公开证据。"
  if @test_build do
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
  end

  def finish_review(%{type: :article, target: %{thread: :post, id: id}}, operation) do
    CMS.Articles.FirstMention.release_review(id, operation)
  end

  def finish_review(_, _), do: {:ok, :disabled}

  @doc "联合夹具装配 CMS 来源扫描及 Subs 站内交接路由。"
  def registry! do
    EventHub.assemble_isolated!(
      [PostPublicationEvents, PostDirectEvents, Subs.MatchEvents, Subs.MatchRechecks],
      [
        subs_post_publication: :runner,
        isolated_post_direct: :runner,
        isolated_subs_inbox: :runner,
        isolated_subs_recheck: :runner
      ],
      [],
      %{instance: "meh-07", build: "joint-v1"}
    )
  end

  @doc "原 P1 接管时只捕获关系，省去旧提及传输。"
  def mention_capture_mode(:post, true), do: :deferred

  def mention_capture_mode(_, _), do: :direct

  @doc "按来源事件校验原事实和匿名当前状态，返回 08 所需的因果身份。"
  def source(source_event_id) do
    with {:ok, event} <-
           EventHub.source_event(registry!(), source_event_id, :post_first_visible, 1),
         %{occurrence_ref: ref} <- event.payload,
         {:ok, info} <- PostPublications.verify([ref]),
         %{^ref => %{status: :public, fact: fact}} <- info,
         true <- event.payload == Map.take(fact, @payload) and event.meta == meta(fact) do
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

  # Keep test-only EventHub assembly and callbacks out of the production
  # command graph rather than exempting their dynamic calls from validation.
  if @test_build do
    def finish(%{plan: _}, %{first_publish?: false}, _), do: {:ok, :republish}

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
           {:ok, event} <-
             EventHub.persist(
               registry!(),
               :post_first_visible,
               1,
               Map.take(fact, @payload),
               meta(fact)
             ),
           {:ok, _} <- PostDirectEvents.register(event, receipts) do
        {:ok, %{fact: fact, source_event_id: event.id}}
      end
    end
  end

  defp meta(fact) do
    %Meta{
      operation_ref: fact.operation_ref,
      suboperation_ref: fact.suboperation_ref,
      occurred_at: fact.occurred_at
    }
  end
end
