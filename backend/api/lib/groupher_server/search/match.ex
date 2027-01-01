defmodule GroupherServer.Search.Match do
  @moduledoc """
  有界的指定资源匹配。调用方提供可信收件人及触发时间，结果按候选键关联。

      规则及可信收件人 -> 直接字段准入 -> CMS 同键确认 -> 结果与实际输入凭据
  """

  alias GroupherServer.{CMS, Search}
  alias Search.{Ctx, Filter, Query}

  @max_candidates 32
  @max_id 9_223_372_036_854_775_807
  @semantics "post-direct:1"

  @doc "查阅 CMS 权威声明，未知资源和字段不推断为已下线。"
  def field_status({:article, :post}, field) when is_binary(field) do
    resolve_status(field, CMS.direct_match_statuses(), CMS.direct_match_fields())
  end

  def field_status(_, _), do: {:ok, :unknown}

  @doc false
  def resolve_status(field, statuses, fields) do
    case Enum.find(statuses, fn {name, _} -> Atom.to_string(name) == field end) do
      {name, :available} ->
        if Map.has_key?(fields, name) do
          {:ok, :available}
        else
          {:ok, :temporarily_unavailable}
        end

      {_, status} when status in [:temporarily_unavailable, :retired, :not_admitted] ->
        {:ok, status}

      _ ->
        {:ok, :unknown}
    end
  end

  @doc "验证单社区和单来源的话题条件，接受全文及直接匹配字段的 AND。"
  def validate_topic(input, community, recipient)
      when is_binary(community) and byte_size(community) > 0 and is_integer(recipient) and
             recipient > 0 do
    with {:ok, query} <- Query.decode(input),
         %Query{
           communities: [^community],
           sort: [],
           sources: [%{"resource" => "artiment", "filter" => filter}]
         } <- query,
         true <- conjunction?(filter),
         {:ok, _} <- Filter.bind(filter, CMS.direct_match_fields(), recipient),
         {:ok, canonical} <- Query.encode(query) do
      {:ok, canonical}
    else
      {:error, _} = error -> error
      _ -> {:error, :unsupported_match_condition}
    end
  end

  def validate_topic(_, _, _), do: {:error, :invalid_match_context}

  defp conjunction?(%{"and" => [_ | _] = children}), do: Enum.all?(children, &conjunction?/1)
  defp conjunction?(%{"field" => _}), do: true
  defp conjunction?(_), do: false

  @doc "单项匹配复用批量执行路径。"
  def match(resource, query, %Ctx{} = ctx) do
    with {:ok, %{"single" => result}} <-
           batch_match(resource, [%{key: "single", query: query}], ctx) do
      result
    end
  end

  @doc "独立校验条目，按实际收件人及固定 UTC 锚点合并已授权输入。"
  def batch_match(
        %{
          type: :article,
          thread: :post,
          article_id: id,
          scope_ref: scope,
          community_ref: community,
          snapshot_id: snapshot
        } = resource,
        candidates,
        %Ctx{purpose: :subscription_match, entry: :match, communities: [community]} = ctx
      )
      when is_binary(community) and byte_size(community) in 1..128 and
             scope in 1..@max_id and is_list(candidates) and
             length(candidates) in 1..@max_candidates do
    with {:ok, ^id} <- Ecto.UUID.cast(id),
         {:ok, ^snapshot} <- Ecto.UUID.cast(snapshot),
         {:ok, entries} <- keyed(candidates) do
      fields = CMS.direct_match_fields()
      started = Ctx.start(ctx)

      {groups, errors} =
        Enum.reduce(entries, {%{}, %{}}, fn {key, entry}, {groups, errors} ->
          case prepare(entry, ctx, fields, community) do
            {:ok, {actor, anchor, {tree, text}}} ->
              member = Map.get(entry, :member_id)

              {Map.update(
                 groups,
                 {actor, anchor, member},
                 [{key, {tree, text}}],
                 &[{key, {tree, text}} | &1]
               ), errors}

            error ->
              {groups, Map.put(errors, key, error)}
          end
        end)

      {:ok,
       Enum.reduce(groups, errors, fn {{actor, anchor, member}, conditions}, results ->
         group_ctx = %{started | actor: actor, anchor: anchor}

         Map.merge(
           results,
           evaluate(Map.put(resource, :member_id, member), conditions, group_ctx)
         )
       end)}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_resource}
    end
  end

  def batch_match(_, _, _), do: {:error, :invalid_match_request}

  defp keyed(entries) do
    Enum.reduce_while(entries, {:ok, %{}}, fn
      %{key: key, query: _} = entry, {:ok, acc}
      when is_binary(key) and byte_size(key) in 1..128 ->
        if String.valid?(key) and not Map.has_key?(acc, key) do
          {:cont, {:ok, Map.put(acc, key, entry)}}
        else
          {:halt, {:error, :invalid_candidate_key}}
        end

      _, _ ->
        {:halt, {:error, :invalid_candidate_key}}
    end)
  end

  defp prepare(entry, ctx, fields, community) do
    actor = Map.get(entry, :actor, ctx.actor)
    anchor = Map.get(entry, :anchor, ctx.anchor)

    with true <- is_integer(actor) and actor in 1..@max_id,
         %DateTime{utc_offset: 0, std_offset: 0} <- anchor,
         {:ok, {filter, text}} <- direct_filter(entry.query, community),
         {:ok, tree} <- Filter.bind(filter, fields, actor) do
      {:ok, {actor, anchor, {tree, text}}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_match_context}
    end
  end

  defp direct_filter(input, community) do
    with {:ok, query} <- Query.decode(input) do
      case query do
        %Query{
          text: text,
          sort: [],
          sources: [%{"resource" => "artiment", "filter" => filter}],
          communities: scope
        }
        when not is_nil(filter) and scope in [nil, [community]] ->
          {:ok, {filter, text}}

        _ ->
          {:error, :unsupported_match_condition}
      end
    end
  end

  defp evaluate(resource, conditions, ctx) do
    direct = Enum.map(conditions, fn {key, {tree, _}} -> {key, tree} end)

    result =
      with {:ok, _} <- within_deadline(ctx),
           {:ok, facts} <- CMS.match_post_conditions(resource, direct, ctx),
           {:ok, _} <- within_deadline(ctx) do
        {:ok, facts}
      end

    case result do
      {:ok, {facts, matches}} ->
        evidence = evidence(resource, facts, ctx)

        results =
          Map.new(conditions, fn {key, {tree, text}} ->
            proof = Map.merge(evidence, %{candidate_key: key, condition_digest: digest(tree)})
            {key, evaluate_text(resource, facts, matches[key], {tree, text}, proof, ctx)}
          end)

        if authorized?(resource, ctx) do
          results
        else
          Map.new(conditions, fn {key, _} -> {key, {:ok, :inaccessible}} end)
        end

      other ->
        Map.new(conditions, fn {key, _} -> {key, other} end)
    end
  end

  defp authorized?(%{private_boundary: boundary, community_id: id, member_id: member}, ctx)
       when is_integer(boundary) and boundary > 0 and is_integer(id) and id > 0 and
              is_integer(member) and member > 0 do
    CMS.verify_private_membership(id, ctx.actor, boundary, member) == {:ok, :eligible}
  end

  defp authorized?(resource, _ctx) do
    is_nil(Map.get(resource, :private_boundary)) and is_nil(resource.member_id)
  end

  defp evaluate_text(resource, %{private_snapshot: source}, matched, {_, ""}, proof, _ctx) do
    proof = private_proof(proof, resource, source)
    result = if matched == true, do: :matched, else: :not_matched
    {:ok, {result, proof}}
  end

  defp evaluate_text(resource, facts, matched, {_, ""}, proof, _ctx) do
    {:ok, {outcome(resource, facts, matched), proof}}
  end

  defp evaluate_text(resource, facts, matched, {tree, text}, proof, ctx) do
    proof = %{
      proof
      | matching_semantics_version: "post-fulltext:1",
        condition_digest: digest({tree, text})
    }

    with true <-
           resource.snapshot_id == facts.snapshot_id or dimensions_only?(tree) or
             Map.has_key?(facts, :private_snapshot),
         {:ok, {hit, index}} <- match_text(resource, facts, text),
         {:ok, _} <- within_deadline(ctx) do
      proof = Map.merge(proof, index)

      proof =
        Map.merge(proof, %{
          snapshot_id: resource.snapshot_id,
          current_snapshot_id: facts.snapshot_id
        })

      result = if matched == true and hit, do: :matched, else: :not_matched
      {:ok, {result, proof}}
    else
      {:error, _} = error -> error
      _ -> {:ok, {:not_ready, proof}}
    end
  end

  defp match_text(resource, %{private_snapshot: source}, text) do
    with {:ok, hit} <- Search.TopicIndex.private_match(resource, source, text) do
      {:ok, {hit, private_proof(%{}, resource, source)}}
    end
  end

  defp match_text(resource, facts, text) do
    Search.TopicIndex.match(resource, facts.snapshot_id, text)
  end

  defp private_proof(proof, resource, source) do
    proof
    |> Map.merge(
      Map.take(resource, [
        :snapshot_id,
        :article_revision,
        :binding_revision,
        :resource_revision,
        :private_boundary,
        :member_id
      ])
    )
    |> Map.merge(%{
      source: :private_snapshot,
      index_watermark: resource.article_revision,
      body_hash: Search.TopicIndex.body_hash(source.title, source.body)
    })
  end

  defp dimensions_only?({:and, children}), do: Enum.all?(children, &dimensions_only?/1)
  defp dimensions_only?({:eq, :type, :article}), do: true
  defp dimensions_only?({:eq, :thread, :post}), do: true
  defp dimensions_only?(_), do: false

  defp within_deadline(ctx) do
    if System.monotonic_time(:millisecond) < ctx.deadline do
      {:ok, :pass}
    else
      {:error, :budget_exceeded}
    end
  end

  defp outcome(%{snapshot_id: snapshot}, %{snapshot_id: snapshot}, true), do: :matched
  defp outcome(%{snapshot_id: snapshot}, %{snapshot_id: snapshot}, _), do: :not_matched
  defp outcome(_, %{previously_public: true}, _), do: :superseded
  defp outcome(_, _, _), do: :not_ready

  defp evidence(resource, facts, ctx) do
    %{
      resource_key: {:article, :post, resource.article_id, resource.scope_ref},
      community_ref: resource.community_ref,
      requested_snapshot_id: resource.snapshot_id,
      snapshot_id: facts.snapshot_id,
      lifecycle: {facts.state, facts.lifecycle_version},
      tag_digest: digest(Enum.sort(facts.tags || [])),
      recipient_id: ctx.actor,
      anchor: ctx.anchor,
      matching_semantics_version: @semantics
    }
  end

  defp digest(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
