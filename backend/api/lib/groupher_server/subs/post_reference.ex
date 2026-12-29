defmodule GroupherServer.Subs.PostReference do
  @moduledoc """
  按引用实例选择被引用 Post 的条件，按来源 Post 的原发生合并站内依据。

      原引用 -> 两端绑定 -> 目标条件与来源读证
  """

  alias GroupherServer.{CMS, EventHub, Subs}

  @doc "核对两端连续实例和目标规则域。"
  def locked(source) do
    with {:ok, state} <- CMS.verify_reference_subscription_in_transaction(source),
         {:ok, domains} <- Subs.Query.boundaries([source.payload.community_ref]) do
      {:ok, state, fact(source), Map.fetch!(domains, source.payload.community_ref)}
    end
  end

  defp fact(%{payload: data, meta: meta}) do
    %{
      option_type: :post_reference,
      private_boundary: data[:private_boundary],
      community_id: community_id(data),
      actor_id: data.actor_id,
      target_ref: data.target_ref,
      scope_ref: data.scope_ref,
      community_ref: data.community_ref,
      operation_ref: meta.operation_ref,
      occurred_at: meta.occurred_at,
      occurrence_ref: data.origin_ref,
      resource_occurrence: "reference:" <> data.origin_ref,
      selection_ref: data.snapshot_ref,
      rule_boundary: data.boundary,
      post_generation: data.generation,
      post_enabled_from_boundary: data.enabled_from
    }
  end

  defp community_id(%{private_boundary: _} = data) do
    GroupherServer.Repo.get!(CMS.Model.BindingInstance, data.scope_ref).community_id
  end

  defp community_id(_), do: nil

  @doc "使用原引用实例复核选择和渠道。"
  def verify(match) do
    with {:ok, source} <- source(match),
         {:ok, state, fact, domain} <- locked(source),
         {:ok, eligible} <- Subs.Persist.ResourceMatches.verify(match, fact, domain) do
      case state do
        :current -> {:ok, :public, fact, eligible}
        :terminated -> {:ok, :closed, fact, :terminated}
      end
    end
  end

  @doc "读侧只接受与原 Match 同一来源的引用。"
  def read_proofs(matches) do
    Enum.reduce_while(matches, {:ok, %{}}, fn match, {:ok, acc} ->
      with {:ok, source} <- source(match),
           {:ok, proof} <- CMS.read_reference_subscription_proof(source, match.recipient_id) do
        proof =
          if Subs.Membership.verify(match, fact(source)) == {:ok, :eligible},
            do: proof,
            else: %{proof | access: :terminated}

        {:cont, {:ok, Map.put(acc, match.match_ref, proof)}}
      else
        _ -> {:halt, {:error, :resource_unverified}}
      end
    end)
  end

  defp source(match) do
    with {:ok, source} <-
           EventHub.source_event(
             Subs.ResourceEvents.registry!(),
             match.source_event_id,
             :subs_reference_scan,
             1
           ),
         original = fact(source),
         fields = ~w(community_ref target_ref scope_ref occurrence_ref resource_occurrence
                     operation_ref selection_ref occurred_at rule_boundary post_generation
                     post_enabled_from_boundary)a,
         true <- match.private_boundary == original.private_boundary,
         true <- Map.take(match, fields) == Map.take(original, fields) do
      {:ok, source}
    else
      _ -> {:error, :resource_unverified}
    end
  end
end
