defmodule GroupherServer.CMS.Articles.PostPublications do
  @moduledoc """
  在首发或审核解除事务中固定发生身份。公共范围按匿名 Gate，私有范围按原社区所有者 Gate 复核选版。

      首发选版 + 连续绑定 -> 当前范围与原成员边界 -> P1 -> 逐收件人复核
                             审核阻断 -> 延迟凭据 -> 审核解除时复核

  当前仅供隔离调用。历史回填不受支持；事件和提及由调用方在同事务挂接。
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Articles.BindingInstances
  alias CMS.Communities.Enable
  alias CMS.Gate.Context.Scope.Article, as: ArticleContext

  @source_fields [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleEvent,
    Author,
    BindingInstance,
    PostPublication
  }

  defmodule Pending do
    @moduledoc """
    保存隔离首发的原连续范围和选版操作，直到审核解除事务登记 P1。

        审核阻断的首发 -> 延迟凭据 -> 解除审核时复核
    """
    use Ecto.Schema

    @schema_prefix "cms"
    @primary_key {:article_id, Ecto.UUID, autogenerate: false}
    schema "pending_post_publications" do
      field(:scope_ref, :integer)
      field(:selection_operation_ref, Ecto.UUID)
      field(:private_boundary, :integer)
    end
  end

  @doc "将原私有边界纳入来源身份，公开发生省略私有字段。"
  def source_fields(%PostPublication{private_boundary: nil} = fact) do
    Map.take(fact, @source_fields)
  end

  def source_fields(%PostPublication{} = fact) do
    Map.take(fact, [:private_boundary | @source_fields])
  end

  @doc "记住被审核阻断的原始连续范围；仅由隔离首发事务调用。"
  def defer_review_in_transaction(binding, operation_ref) do
    if review_blocked?(binding) do
      with {:ok, [instance]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]),
           {:ok, boundary} <-
             CMS.Communities.PrivateMembers.boundary_in_transaction(instance.community_id),
           {:ok, _} <-
             Repo.insert(%Pending{
               article_id: binding.article_id,
               scope_ref: instance.id,
               private_boundary: boundary,
               selection_operation_ref: operation_ref
             }) do
        {:ok, :unavailable}
      end
    else
      {:ok, :unavailable}
    end
  end

  @doc "审核写入完成后，在同事务内按原首发选版和连续范围尝试登记。"
  def release_review_in_transaction(article_id, operation_ref, domains) do
    case Repo.get(Pending, article_id) do
      nil ->
        {:ok, :unavailable}

      pending ->
        case Repo.get(BindingInstance, pending.scope_ref) do
          %BindingInstance{article_id: ^article_id, closed_at: nil} = instance ->
            release_pending(instance, pending, operation_ref, domains)

          _ ->
            discard_pending(pending)
        end
    end
  end

  defp release_pending(instance, pending, operation_ref, domains) do
    scope = instance.community_id

    resolution =
      from(block in CMS.Model.ArticleReviewBlock,
        where:
          block.article_id == ^instance.article_id and block.resolved_by_ref == ^operation_ref and
            (is_nil(block.community_id) or block.community_id == ^scope)
      )

    if Repo.exists?(resolution) do
      release_selection(instance, pending, operation_ref, domains)
    else
      {:ok, :unavailable}
    end
  end

  defp release_selection(instance, pending, operation_ref, domains) do
    case Repo.one(
           first_selection(instance, pending.selection_operation_ref, pending.private_boundary)
         ) do
      %{published_at: published_at, enable: enable} = selection when not is_nil(published_at) ->
        case Enable.allow_thread(%{dashboard: %{enable: enable}}, :post) do
          {:ok, :post} ->
            with {:ok, fact} <-
                   insert(instance, operation_ref, selection, domains, pending.private_boundary),
                 {:ok, _} <- Repo.delete(pending) do
              {:ok, fact}
            end

          {:error, _} ->
            discard_pending(pending)
        end

      %{published_at: nil} ->
        if review_blocked?(instance), do: {:ok, :unavailable}, else: discard_pending(pending)

      nil ->
        discard_pending(pending)
    end
  end

  defp review_blocked?(%{article_id: article_id, community_id: community_id}) do
    Repo.exists?(
      from(block in CMS.Model.ArticleReviewBlock,
        where:
          block.article_id == ^article_id and is_nil(block.resolved_at) and
            (is_nil(block.community_id) or block.community_id == ^community_id)
      )
    )
  end

  defp discard_pending(pending) do
    with {:ok, _} <- Repo.delete(pending), do: {:ok, :unavailable}
  end

  @doc """
  首发调用方须持有社区、文章和选版锁，在 History 与标签完成后调用并传播错误。
  `domains` 是取得文章锁前通过 Subs 域共享锁读取的证据；缺证不阻止 P1 入账。
  不得在来源事务提交后补认领，也不得用审核、恢复或迁入操作调用本入口。
  """
  def record_in_transaction(%ArticleBinding{thread: :post} = binding, operation_ref, domains)
      when is_map(domains) do
    case record(binding, operation_ref, domains) do
      {:ok, {:unavailable, reason}} -> {:error, reason}
      result -> result
    end
  end

  @doc "原命令选版后按当前范围决定是否入账；阻断不撤销选版。"
  def record_visible_in_transaction(
        %ArticleBinding{thread: :post} = binding,
        operation_ref,
        domains
      )
      when is_map(domains) do
    case record(binding, operation_ref, domains) do
      {:ok, {:unavailable, _reason}} -> {:ok, :unavailable}
      result -> result
    end
  end

  defp record(binding, operation_ref, domains) do
    with true <- Repo.in_transaction?(),
         {:ok, operation_ref} <- Ecto.UUID.cast(operation_ref),
         {:ok, [instance]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]) do
      case Repo.get_by(PostPublication, scope_ref: instance.id) do
        nil -> record_first(instance, operation_ref, domains)
        %PostPublication{operation_ref: ^operation_ref} = fact -> {:ok, fact}
        %PostPublication{} -> {:error, :publication_already_recorded}
      end
    else
      false -> {:error, :transaction_required}
      :error -> {:error, :invalid_publication_operation}
      {:error, _} = error -> error
    end
  end

  @doc """
  按发生 UUID 批量返回 CMS 原证据与当前状态。缺失 UUID 不在结果中。
  `:public` 表示当前正式选版有效。私有范围还须核对原成员实例和收件人当前 Gate。
  当前选版单独返回，编辑不会覆盖原 `selection_ref`。
  读时快照不为之后的交付提供锁或权限租约。
  """
  def verify([]), do: {:ok, %{}}

  def verify(occurrence_refs) when is_list(occurrence_refs) do
    refs = Enum.map(occurrence_refs, &Ecto.UUID.cast/1)

    if :error in refs do
      {:error, :invalid_publication_occurrence}
    else
      ids = Enum.map(refs, &elem(&1, 1))

      rows = verify_scope(ids, nil)

      scopes =
        for {fact, _, _, _, _, _, _} <- rows, not is_nil(fact.private_boundary) do
          {fact.community_id, fact.occurrence_ref}
        end
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

      private =
        Enum.flat_map(scopes, fn {community_id, refs} ->
          verify_scope(refs, private_owner(community_id))
        end)

      {:ok, Map.new(rows ++ private, &verification/1)}
    end
  end

  defp verify_scope([], _), do: []

  defp verify_scope(ids, viewer) do
    from(fact in PostPublication,
      join: instance in BindingInstance,
      on: instance.id == fact.scope_ref,
      left_join: public in subquery(public_scopes(viewer)),
      on:
        public.physical_binding_id == fact.physical_binding_id and
          public.target_ref == fact.target_ref and public.community_id == fact.community_id and
          public.community_ref == fact.community_ref,
      where: fact.occurrence_ref in ^ids,
      select:
        {fact, instance, public.current_selection_ref, public.enable,
         public.article_lifecycle_version, public.community_lifecycle_version,
         public.article_state}
    )
    |> Repo.all()
  end

  defp verification(
         {fact, instance, selection, enable, article_version, community_version, article_state}
       ) do
    status =
      cond do
        not same_scope?(fact, instance) ->
          :unverified

        not is_nil(instance.closed_at) ->
          :terminated

        is_nil(selection) ->
          :unavailable

        match?({:ok, :post}, Enable.allow_thread(%{dashboard: %{enable: enable}}, :post)) ->
          :public

        true ->
          :unavailable
      end

    {fact.occurrence_ref,
     %{
       fact: fact,
       visibility: if(fact.private_boundary, do: :private, else: :public),
       status: status,
       current_selection_ref: if(status == :public, do: selection),
       community_lifecycle_version: community_version,
       original_visibility?:
         status == :public and community_version == fact.community_lifecycle_version and
           continuous_article_visibility?(
             article_state,
             article_version,
             fact.article_lifecycle_version
           )
     }}
  end

  # 首发必为 published。下一代直接进入 archived 时，两个状态均处于公开 Gate 内。
  # 更大的版本差不能证明期间从未回收或转为草稿。
  defp continuous_article_visibility?(:archived, current, original)
       when is_integer(original) and current == original + 1 do
    true
  end

  defp continuous_article_visibility?(_, current, original) do
    is_integer(current) and current == original
  end

  defp same_scope?(fact, instance) do
    fact.target_ref == instance.article_id and fact.community_id == instance.community_id and
      fact.community_ref == instance.community_ref and
      fact.physical_binding_id == instance.physical_binding_id
  end

  defp record_first(instance, operation_ref, domains) do
    with {:ok, boundary} <-
           CMS.Communities.PrivateMembers.boundary_in_transaction(instance.community_id) do
      record_selection(instance, operation_ref, domains, boundary)
    end
  end

  defp record_selection(instance, operation_ref, domains, boundary) do
    case Repo.one(first_selection(instance, operation_ref, boundary)) do
      nil ->
        {:error, :unverified_publication_selection}

      %{published_at: nil} ->
        {:ok, {:unavailable, :unverified_publication_selection}}

      %{enable: enable} = selection ->
        case Enable.allow_thread(%{dashboard: %{enable: enable}}, :post) do
          {:ok, :post} ->
            insert(instance, operation_ref, selection, domains, boundary)

          {:error, reason} ->
            {:ok, {:unavailable, reason}}
        end
    end
  end

  defp first_selection(instance, operation_ref, private_boundary) do
    viewer = if private_boundary, do: private_owner(instance.community_id)

    other_publish =
      from(other in ArticleEvent,
        where:
          other.article_id == parent_as(:selection).article_id and other.type == :publish and
            other.sequence != parent_as(:selection).sequence
      )

    from(event in ArticleEvent,
      as: :selection,
      left_join: public in subquery(public_scopes(viewer)),
      on:
        public.target_ref == event.article_id and
          public.current_selection_ref == event.after_snapshot_id and
          public.physical_binding_id == ^instance.physical_binding_id and
          public.community_id == event.source_community_id and
          public.community_ref == ^instance.community_ref and
          not is_nil(public.community_lifecycle_version),
      where:
        event.article_id == ^instance.article_id and event.operation_ref == ^operation_ref and
          event.source_community_id == ^instance.community_id and event.type == :publish and
          is_nil(event.before_snapshot_id) and not exists(subquery(other_publish)),
      select: %{
        author_id: public.author_id,
        selection_ref: event.after_snapshot_id,
        selection_operation_ref: event.operation_ref,
        published_at: public.published_at,
        article_lifecycle_version: public.article_lifecycle_version,
        community_lifecycle_version: public.community_lifecycle_version,
        enable: public.enable
      }
    )
  end

  defp private_owner(community_id) do
    Repo.one(
      from(c in CMS.Model.Community,
        join: user in Accounts.Model.User,
        on: user.id == c.user_id,
        where: c.id == ^community_id,
        select: user
      )
    )
  end

  defp public_scopes(viewer) do
    blocked =
      from(block in CMS.Model.ArticleReviewBlock,
        where:
          block.article_id == parent_as(:publication_article).id and is_nil(block.resolved_at) and
            (is_nil(block.community_id) or block.community_id == parent_as(:gate_community).id)
      )

    Article
    |> from(as: :publication_article)
    |> CMS.Gate.scope(viewer, :read, ArticleContext.public(:post))
    |> where(not exists(subquery(blocked)))
    |> join(:inner, [article], author in Author, on: author.id == article.author_id, as: :author)
    |> join(:left, [gate_community: community], dashboard in assoc(community, :dashboard),
      as: :dashboard
    )
    |> select(
      [
        article,
        gate_article_binding: binding,
        gate_community: community,
        gate_article_public: public,
        author: author,
        dashboard: dashboard,
        gate_article_lifecycle: lifecycle,
        gate_community_lifecycle: community_lifecycle
      ],
      %{
        target_ref: article.id,
        physical_binding_id: binding.id,
        community_id: community.id,
        community_ref: community.ref,
        current_selection_ref: public.snapshot_id,
        published_at: public.published_at,
        author_id: author.user_id,
        article_lifecycle_version: lifecycle.version,
        article_state: lifecycle.state,
        community_lifecycle_version: community_lifecycle.version,
        enable: dashboard.enable
      }
    )
  end

  defp insert(instance, operation_ref, selection, domains, private_boundary) do
    attrs =
      selection
      |> Map.drop([:enable, :article_state])
      |> Map.merge(%{
        occurrence_ref: Ecto.UUID.generate(),
        target_ref: instance.article_id,
        scope_ref: instance.id,
        physical_binding_id: instance.physical_binding_id,
        community_id: instance.community_id,
        community_ref: instance.community_ref,
        private_boundary: private_boundary,
        operation_ref: operation_ref,
        suboperation_ref: Integer.to_string(instance.id),
        occurred_at: DateTime.utc_now(:second)
      })
      |> Map.merge(rule_proof(instance.community_ref, domains))

    Repo.insert(struct!(PostPublication, attrs))
  end

  defp rule_proof(ref, domains) do
    case domains do
      %{
        ^ref => %{
          community_ref: ^ref,
          boundary: boundary,
          post_generation: generation,
          post_enabled_from_boundary: start
        }
      }
      when is_integer(boundary) and is_integer(generation) and generation > 0 and
             is_integer(start) and start >= 0 and start <= boundary ->
        %{rule_boundary: boundary, post_generation: generation, post_enabled_from_boundary: start}

      _ ->
        %{}
    end
  end
end
