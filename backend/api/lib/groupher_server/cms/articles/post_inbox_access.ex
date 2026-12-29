defmodule GroupherServer.CMS.Articles.PostInboxAccess do
  @moduledoc """
  批量核对 Post 首发站内消息的原发生、独立理由和当前公开范围。

      本人消息事实 -> P1 / R / Match -> 原逻辑 Binding 与当前 Gate -> 可见定位
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, EventHub, Messaging, Repo, Subs}
  alias Accounts.Model.User
  alias CMS.Articles.PostPublicationJoint

  alias CMS.Model.{
    Article,
    ArticleBindingTrash,
    ArticleLifecycle,
    BindingInstance,
    CommunityLifecycle,
    PostPublication
  }

  alias CMS.Model.Mentions.{Receipt, Relation}
  alias Messaging.DirectPreferences.Proof
  alias Subs.Model.{Condition, ConditionChannel, Match, RuleDomain, Subscription}

  @source_fields [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]
  @match_origin_fields @source_fields ++
                         [
                           :operation_ref,
                           :occurred_at,
                           :rule_boundary,
                           :post_generation,
                           :post_enabled_from_boundary
                         ]

  @doc """
  在收件人读事务内核对最多 500 条 P1。定位仅为已授权记录返回。
  reasons 包含已确认依据。已读的撤权订阅使用 subscription_history 标识。
  """
  def proofs(recipient, rows, registry \\ nil)

  def proofs(_, [], _), do: {:ok, {MapSet.new(), %{}, %{}}}

  def proofs(recipient, rows, registry)
      when is_integer(recipient) and recipient > 0 and length(rows) <= 500 do
    with true <- Repo.in_transaction?(),
         %User{} = viewer <- Repo.get(User, recipient),
         true <- Enum.all?(rows, &valid_row?/1),
         {:ok, facts} <- origins(rows, recipient, registry),
         {:ok, dependencies} <-
           binding_dependencies(Enum.map(facts, fn {_, {fact, _}} -> fact.scope_ref end)),
         {:ok, targets} <- current_targets(viewer, facts),
         reasons = Enum.flat_map(rows, & &1.reasons),
         mentions <- mentions(recipient, reasons),
         matches <- subscriptions(recipient, reasons),
         {:ok, matches} <- topic_proofs(recipient, rows, matches) do
      versions =
        Map.new(rows, fn %{notice_id: id, scope: {"binding", scope}} ->
          {id, Map.fetch!(dependencies, scope)}
        end)

      Enum.reduce_while(rows, {:ok, {MapSet.new(), versions, %{}}}, fn row, result ->
        {fact, source} = Map.fetch!(facts, elem(row.occurrence, 1))
        proof(row, fact, source, targets[fact.occurrence_ref], mentions, matches, result)
      end)
    else
      _ -> {:error, :unavailable}
    end
  end

  def proofs(_, _, _), do: {:error, :unavailable}

  defp valid_row?(%{
         notice_id: id,
         occurrence: {"publication", ref},
         scope: {"binding", scope},
         reasons: reasons
       })
       when is_integer(id) and is_integer(scope) and scope > 0 and is_list(reasons) do
    Ecto.UUID.cast(ref) == {:ok, ref} and Enum.all?(reasons, &valid_reason?/1)
  end

  defp valid_row?(_), do: false

  defp valid_reason?({"mention", ref, :email}), do: Ecto.UUID.cast(ref) == {:ok, ref}

  defp valid_reason?({type, ref, generation})
       when type in ["mention", "subscription", "subscription_history"] and is_integer(generation) and
              generation > 0 do
    Ecto.UUID.cast(ref) == {:ok, ref}
  end

  defp valid_reason?(_), do: false

  defp verify_source(nil, %{expected_routes: %{"unused_reason" => "原站内首发事实"}} = origin) do
    EventHub.verify_source(EventHub.comment_outbox!(), origin)
  end

  defp verify_source(nil, origin), do: PostPublicationJoint.verify_source(origin)
  defp verify_source(registry, origin), do: EventHub.verify_source(registry, origin)

  defp origins(rows, recipient, registry) do
    refs = Enum.map(rows, &elem(&1.occurrence, 1))
    keys = Enum.map(refs, &Jason.encode!([&1]))

    facts =
      Repo.all(
        from(f in PostPublication,
          join: source in EventHub.Model.Event,
          on:
            source.type == "post_first_visible" and source.business_key in ^keys and
              fragment("?->>'occurrence_ref' = ?::text", source.payload, f.occurrence_ref),
          where: f.occurrence_ref in ^refs,
          select: {f, source}
        )
      )
      |> Map.new(fn {fact, origin} -> {fact.occurrence_ref, {fact, origin}} end)

    if Enum.all?(rows, &origin_valid?(&1, facts, recipient, registry)) do
      {:ok, facts}
    else
      {:error, :unavailable}
    end
  end

  defp origin_valid?(row, facts, recipient, registry) do
    {"binding", scope} = row.scope
    {"publication", occurrence} = row.occurrence

    with {%PostPublication{scope_ref: ^scope} = fact, origin} <- facts[occurrence],
         true <- actor_matches?(row, fact) and recipient != fact.author_id,
         true <- DateTime.compare(row.occurred_at, fact.occurred_at) == :eq,
         {:ok, source} <- verify_source(registry, origin) do
      Map.delete(source.payload, :recovery_deadline) ==
        CMS.Articles.PostPublications.source_fields(fact) and
        source.meta.operation_ref == fact.operation_ref and
        source.meta.occurred_at == fact.occurred_at and
        source.meta.suboperation_ref == fact.suboperation_ref
    else
      _ -> false
    end
  end

  defp actor_matches?(%{reasons: [{"mention", _, :email}]}, _), do: true
  defp actor_matches?(row, fact), do: row.actor_id == fact.author_id

  @doc "按连续绑定保存生命周期与公开性版本，隐藏期间也可用于站内扫描复验。"
  def binding_dependencies(scope_refs) do
    ids = Enum.uniq(scope_refs)

    rows =
      Repo.all(
        from(i in BindingInstance,
          join: a in ArticleLifecycle,
          on: a.article_id == i.article_id,
          join: c in CommunityLifecycle,
          on: c.community_id == i.community_id,
          left_join: private in "private_communities",
          prefix: "cms",
          on: private.community_id == i.community_id,
          left_join: trash in ArticleBindingTrash,
          on: trash.binding_id == i.physical_binding_id,
          where: i.id in ^ids,
          select:
            {i.id, i.article_id, a.version, i.community_id, c.version,
             is_nil(i.closed_at) and is_nil(trash.id), private.boundary}
        )
      )

    dependencies =
      Map.new(rows, fn {scope, article, article_version, community, community_version, open,
                        boundary} ->
        versions = %{
          "article:#{article}" => article_version,
          "binding:#{scope}" => if(open, do: 1, else: 2),
          Integer.to_string(community) => community_version
        }

        versions =
          if boundary, do: Map.put(versions, "private:#{community}", boundary), else: versions

        {scope, versions}
      end)

    if map_size(dependencies) == length(ids) do
      {:ok, dependencies}
    else
      {:error, :unavailable}
    end
  end

  @doc "核对首发原站点对收件人当前可见。"
  def visible_to?(recipient, fact) do
    with %User{} = viewer <- Repo.get(User, recipient),
         {:ok, targets} <- current_targets(viewer, %{fact.occurrence_ref => {fact, nil}}) do
      target_matches?(targets[fact.occurrence_ref], fact)
    else
      _ -> false
    end
  end

  defp current_targets(viewer, facts) do
    instances = Enum.map(facts, fn {_, {fact, _}} -> fact.scope_ref end)

    with %Ecto.Query{} = query <-
           CMS.Gate.scope(Article, viewer, :read, CMS.Gate.Context.Scope.Article.public(:post)) do
      rows =
        Repo.all(
          from(
            [
              article,
              gate_community: community,
              gate_article_binding: binding,
              gate_article_public: public,
              gate_community_lifecycle: life
            ] in query,
            join: instance in BindingInstance,
            on:
              instance.id in ^instances and instance.physical_binding_id == binding.id and
                instance.article_id == article.id and instance.community_id == community.id and
                instance.community_ref == community.ref and is_nil(instance.closed_at),
            join: author in assoc(article, :author),
            select: %{
              scope_ref: instance.id,
              article_id: article.id,
              author_id: author.user_id,
              binding_id: binding.id,
              community_id: community.id,
              community: community.slug,
              version: life.version,
              inner_id: binding.inner_id,
              title: public.title,
              snapshot_id: public.snapshot_id
            }
          )
        )
        |> Map.new(&{&1.scope_ref, &1})

      {:ok, Map.new(facts, fn {ref, {fact, _}} -> {ref, rows[fact.scope_ref]} end)}
    end
  end

  defp mentions(recipient, reasons) do
    ids = for {"mention", id, _} <- reasons, do: id

    Repo.all(
      from(r in Receipt,
        left_join: edge in Relation,
        on: edge.id == r.instance_id,
        left_join: proof in Proof,
        on: proof.instance_id == r.instance_id and proof.scope_ref == r.scope_ref,
        where:
          r.instance_id in ^ids and r.recipient_id == ^recipient and r.scope_type == :binding,
        select: {r, edge, proof}
      )
    )
    |> Map.new(fn {r, edge, proof} -> {{r.instance_id, r.scope_ref}, {r, edge, proof}} end)
  end

  defp subscriptions(recipient, reasons) do
    ids = for {type, id, _} <- reasons, type in ["subscription", "subscription_history"], do: id

    Repo.all(
      from(m in Match,
        left_join: domain in RuleDomain,
        on: domain.community_ref == m.community_ref,
        left_join: s in Subscription,
        on: s.id == m.subscription_id,
        left_join: c in Condition,
        on: c.id == m.condition_id,
        left_join: channel in ConditionChannel,
        on: channel.condition_id == c.id and channel.channel_type == :inbox,
        where:
          m.match_ref in ^ids and m.recipient_id == ^recipient and
            m.authorization_type in [:public_post, :public_post_topic],
        select:
          {m,
           is_nil(domain.retired_at) and domain.boundary >= m.rule_boundary and
             domain.post_generation == m.post_generation and
             domain.post_enabled_from_boundary == m.post_enabled_from_boundary and
             s.user_id == m.recipient_id and s.community_ref == m.community_ref and
             is_nil(s.cancelled_at_boundary) and
             c.subscription_id == s.id and c.community_ref == m.community_ref and
             c.resource_scope_ref == 0 and c.option_type == :post_publication and
             is_nil(c.ended_at_boundary) and
             c.active_period == m.active_period and c.active_from_boundary == m.condition_start and
             channel.generation == m.channel_generation and
             channel.enabled_from_boundary == m.channel_start}
      )
    )
    |> Map.new(fn {m, current} -> {m.match_ref, {m, current}} end)
  end

  defp topic_proofs(recipient, rows, matches) do
    anchors =
      for row <- rows,
          {type, ref, generation} <- row.reasons,
          type in ["subscription", "subscription_history"],
          {%Match{authorization_type: :public_post_topic, condition_option_type: :post_topic}, _} <-
            [matches[ref]] do
        %{
          match_ref: ref,
          scope_ref: elem(row.scope, 1),
          occurrence_ref: elem(row.occurrence, 1),
          actor_id: row.actor_id,
          occurred_at: row.occurred_at,
          generation: generation
        }
      end

    anchors
    |> Enum.uniq()
    |> Enum.chunk_every(100)
    |> Enum.reduce_while({:ok, matches}, fn batch, {:ok, acc} ->
      case Subs.verify_post_topic_reads_in_transaction(recipient, batch) do
        {:ok, proofs} ->
          {:cont,
           {:ok, Enum.reduce(proofs, acc, fn {ref, proof}, out -> Map.put(out, ref, proof) end)}}

        {:error, _} ->
          {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp proof(row, fact, source, target, mentions, matches, {:ok, {visible, versions, locations}}) do
    roles = Enum.map(row.reasons, &role(&1, fact, source, target, mentions, matches))

    if :unknown in roles do
      {:halt, {:error, :unavailable}}
    else
      result =
        if target_matches?(target, fact) and
             (:active in roles or (Map.get(row, :read, false) and :history in roles)) do
          id = row.notice_id

          location = %{
            thread: :post,
            community: target.community,
            inner_id: target.inner_id,
            title: target.title
          }

          {:ok, {MapSet.put(visible, id), versions, Map.put(locations, id, location)}}
        else
          {:ok, {visible, versions, locations}}
        end

      {:cont, result}
    end
  end

  defp target_matches?(target, fact) when is_map(target) do
    target.article_id == fact.target_ref and target.author_id == fact.author_id and
      target.binding_id == fact.physical_binding_id and target.community_id == fact.community_id
  end

  defp target_matches?(_, _), do: false

  defp role({"mention", id, generation}, fact, _source, target, mentions, _matches) do
    with {%Receipt{} = r, edge, %Proof{} = proof} <- mentions[{id, fact.scope_ref}],
         true <- r.occurrence_type == :publication and r.source_type == :post,
         true <- r.source_ref == fact.target_ref and r.selection_ref == fact.selection_ref,
         true <- r.occurrence_ref == fact.occurrence_ref and r.occurred_at == fact.occurred_at,
         true <-
           proof.recipient_id == r.recipient_id and channel_matches?(proof, generation),
         true <-
           proof.occurrence_ref == fact.occurrence_ref and proof.occurred_at == fact.occurred_at do
      cond do
        CMS.Articles.MentionAudience.verify(fact, proof) != {:ok, :eligible} ->
          :ended

        r.revoked_at || r.withdrawn_at ->
          :ended

        is_nil(target) ->
          :ended

        not is_nil(edge) and edge.snapshot_id != target.snapshot_id ->
          :unknown

        match?(
          %Relation{
            source_article_id: article,
            target_user_id: recipient,
            reference_type: :inline_mention
          }
          when article == r.source_ref and recipient == r.recipient_id,
          edge
        ) ->
          :active

        true ->
          :unknown
      end
    else
      _ -> :unknown
    end
  end

  defp role({type, id, generation}, fact, source, _target, _mentions, matches)
       when type in ["subscription", "subscription_history"] do
    case matches[id] do
      %{
        match: %Match{authorization_type: :public_post_topic} = match,
        access: access,
        eligibility: eligibility
      } ->
        if verified_match?(match, generation, fact, source) do
          subscription_role(type, access == :public, eligibility == :eligible)
        else
          :unknown
        end

      {%Match{authorization_type: :public_post, condition_option_type: :post_publication} = match,
       current} ->
        if verified_match?(match, generation, fact, source) do
          authorized = Subs.verify_membership(match, fact) == {:ok, :eligible}
          subscription_role(type, authorized, current)
        else
          :unknown
        end

      _ ->
        :unknown
    end
  end

  defp channel_matches?(proof, :email) do
    is_integer(proof.generation) and proof.generation > 0 and is_boolean(proof.enabled)
  end

  defp channel_matches?(proof, generation), do: proof.enabled and proof.generation == generation

  defp subscription_role("subscription", true, true), do: :active
  defp subscription_role(_, true, _), do: :history
  defp subscription_role(_, false, _), do: :ended

  defp verified_match?(match, generation, fact, source) do
    match.source_event_id == source.id and match.channel_generation == generation and
      Map.take(match, @match_origin_fields) == Map.take(fact, @match_origin_fields)
  end
end
