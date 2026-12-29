defmodule GroupherServer.Subs.DocRelease do
  @moduledoc """
  从原 Doc 发布选择本人条件并复核原绑定、资格和阅读锚点。

      Doc 封存发布 -> 绑定与规则域 -> 本人条件 -> Match 读证
  """

  alias GroupherServer.{CMS, EventHub, Repo, Subs}

  @doc "只在原 Doc 发布仍有效时核对当前规则域。"
  def locked(source) do
    with {:ok, state} <- CMS.verify_doc_subscription_in_transaction(source),
         {:ok, domains} <- Subs.Query.boundaries([source.payload.community_ref]) do
      {:ok, state, fact(source), Map.fetch!(domains, source.payload.community_ref)}
    end
  end

  @doc "原 Doc 发布身份不能从当前状态重建。"
  def fact(%{payload: data, meta: meta}) do
    %{
      option_type: :doc_release,
      community_id: Repo.get!(CMS.Model.BindingInstance, data.scope_ref).community_id,
      private_boundary: Map.get(data, :private_boundary),
      actor_id: data.actor_id,
      target_ref: data.target_ref,
      scope_ref: data.scope_ref,
      community_ref: data.community_ref,
      operation_ref: meta.operation_ref,
      occurred_at: meta.occurred_at,
      occurrence_ref: data.origin_ref,
      resource_occurrence: "doc:" <> to_string(data.release_id) <> ":" <> data.origin_ref,
      selection_ref: data.snapshot_ref,
      rule_boundary: data.boundary,
      post_generation: data.generation,
      post_enabled_from_boundary: data.enabled_from
    }
  end

  @doc "复核原活动、规则和当前授权。"
  def verify(match) do
    with {:ok, source} <-
           EventHub.source_event(
             Subs.ResourceEvents.registry!(),
             match.source_event_id,
             :subs_doc_release_scan,
             1
           ),
         {:ok, state, fact, domain} <- locked(source),
         {:ok, eligible} <- Subs.Persist.ResourceMatches.verify(match, fact, domain) do
      case state do
        :current -> {:ok, :public, fact, eligible}
        :terminated -> {:ok, :closed, fact, :terminated}
      end
    end
  end

  @doc "读取原 Doc 发布证明，当前访问和原订阅区间独立判断。"
  def read_proofs(matches) do
    Enum.reduce_while(matches, {:ok, %{}}, fn match, {:ok, acc} ->
      with {:ok, source} <-
             EventHub.source_event(
               Subs.ResourceEvents.registry!(),
               match.source_event_id,
               :subs_doc_release_scan,
               1
             ),
           {:ok, proof} <- CMS.read_doc_subscription_proof(source, match),
           true <- fact(source).resource_occurrence == match.resource_occurrence do
        {:cont, {:ok, Map.put(acc, match.match_ref, proof)}}
      else
        _ -> {:halt, {:error, :resource_unverified}}
      end
    end)
  end
end
