defmodule GroupherServer.CMS.Mentions.SubscriptionSource do
  @moduledoc """
  订阅接入公开 Post 和同一私有社区内两端连续的新增文章链接实例。

      正文引用 -> 新关系实例 -> 订阅扫描及删除重查
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Subs}
  alias CMS.Model.{Article, ArticleEvent, BindingInstance, CommandReceipt}
  alias CMS.Model.Mentions.Relation

  @doc "只有原 Post 发布者可在同一私有社区解析文章链接。"
  def private_viewer(%{source: %{type: :post}, community_id: id}, %{author_id: _} = source, mode) do
    actor =
      case mode do
        {_, id} when is_integer(id) -> id
        _ -> source.author_id
      end

    with true <- Subs.resource_enabled?(),
         {:ok, boundary} when boundary > 0 <- CMS.Communities.PrivateMembers.boundary(id),
         %GroupherServer.Accounts.Model.User{} = viewer <-
           Repo.get(GroupherServer.Accounts.Model.User, actor) do
      viewer
    else
      _ -> nil
    end
  end

  def private_viewer(_, _, _), do: nil

  @doc "同一正文中的重复引用和连续编辑只认领一次。"
  def capture(%{source: %{type: :post}} = selection, source, previous, current, mode) do
    if Subs.resource_enabled?() do
      prior = MapSet.new(previous, & &1.id)

      edges =
        Enum.filter(current, fn edge ->
          edge.reference_type == :link and is_binary(edge.target_article_id) and
            is_integer(edge.target_binding_ref) and
            edge.source_article_id != edge.target_article_id and
            not MapSet.member?(prior, edge.id)
        end)

      actor_id =
        case mode do
          {_, id} when is_integer(id) -> id
          _ -> source.author_id
        end

      register(selection, edges, actor_id)
    else
      {:ok, :disabled}
    end
  end

  def capture(_, _, _, _, _), do: {:ok, :outside}

  @doc "在原发表事务中登记已移除引用的重查。"
  def removed(%{source: %{type: :post}} = selection, ids) do
    Subs.references_removed_in_transaction(ids, selection.operation_ref)
  end

  def removed(_, _), do: {:ok, :outside}

  defp register(_, [], _), do: {:ok, :unchanged}

  defp register(selection, edges, actor_id) do
    ids = Enum.map(edges, & &1.target_binding_ref)
    scopes = Repo.all(from(i in BindingInstance, where: i.id in ^ids and is_nil(i.closed_at)))
    instances = Map.new(scopes, &{&1.id, &1})
    refs = Enum.map(scopes, & &1.community_ref)

    with {:ok, domains} <- Subs.available_boundaries_in_transaction(refs),
         %BindingInstance{} = source <- Repo.get(BindingInstance, selection.binding_ref),
         {:ok, boundary} <-
           CMS.Communities.PrivateMembers.boundary_in_transaction(source.community_id) do
      previous =
        Repo.exists?(
          from(event in ArticleEvent,
            where: event.article_id == ^selection.source.article_id and event.type == :publish,
            where: event.operation_ref != ^selection.operation_ref
          )
        )

      type = if previous, do: "edit", else: "publication"
      selection = Map.put(selection, :occurrence_type, type)

      Enum.reduce_while(edges, {:ok, :registered}, fn edge, result ->
        instance = instances[edge.target_binding_ref]

        case instance && domains[instance.community_ref] do
          %{post_enabled_from_boundary: start} = domain when is_integer(start) ->
            if visible_pair?(source, instance, boundary) do
              domain = Map.put(domain, :private_boundary, boundary)

              case Subs.register_reference_in_transaction(
                     edge,
                     instance,
                     selection,
                     actor_id,
                     domain
                   ) do
                {:ok, _} -> {:cont, result}
                {:error, _} = error -> {:halt, error}
              end
            else
              {:cont, result}
            end

          _ ->
            {:cont, result}
        end
      end)
    else
      nil -> {:error, :reference_scope_unverified}
      {:error, _} = error -> error
    end
  end

  defp visible?(instance, viewer) do
    Article
    |> CMS.Gate.scope(viewer, :read, CMS.Gate.Context.Scope.Article.public(:post))
    |> where(
      [a, gate_article_binding: b],
      a.id == ^instance.article_id and b.id == ^instance.physical_binding_id
    )
    |> Repo.exists?()
  end

  defp visible_pair?(source, target, nil), do: visible?(source, nil) and visible?(target, nil)

  defp visible_pair?(source, target, boundary) do
    with true <- source.community_id == target.community_id,
         %CMS.Model.Community{user_id: owner} <-
           Repo.get(CMS.Model.Community, source.community_id),
         %GroupherServer.Accounts.Model.User{} = viewer <-
           Repo.get(GroupherServer.Accounts.Model.User, owner),
         {:ok, current} <- CMS.Communities.PrivateMembers.boundary(source.community_id),
         true <- is_integer(boundary) and boundary > 0 and current >= boundary do
      visible?(source, viewer) and visible?(target, viewer) and
        not Repo.exists?(
          from(b in CMS.Model.ArticleReviewBlock,
            where:
              b.article_id in ^[source.article_id, target.article_id] and is_nil(b.resolved_at),
            where: is_nil(b.community_id) or b.community_id == ^source.community_id
          )
        )
    else
      _ -> false
    end
  end

  @doc "原实例失效后只返回终止，不使用同目标的新增实例替换。"
  def verify(%{type: :subs_reference_scan, payload: data, meta: meta}) do
    check(data, meta, :write, nil)
  end

  @doc "读侧按本人核验两端可见性，不获取 CMS 写锁。"
  def read_proof(%{type: :subs_reference_scan, payload: data, meta: meta}, recipient) do
    with %GroupherServer.Accounts.Model.User{} = viewer <-
           Repo.get(GroupherServer.Accounts.Model.User, recipient),
         {:ok, state} <- check(data, meta, :read, viewer) do
      type = if data.occurrence_type == "publication", do: :publication, else: :edit
      access = if state == :current, do: :public, else: :terminated

      {:ok,
       %{
         access: access,
         actor_id: data.actor_id,
         target_ref: data.source_ref,
         source_scope: data.source_scope,
         occurrence_type: type,
         versions: %{}
       }}
    else
      _ -> {:error, :reference_scope_unverified}
    end
  end

  defp check(data, meta, mode, viewer) do
    with true <- Repo.in_transaction?(),
         true <- meta.suboperation_ref == data.origin_ref,
         %BindingInstance{} = source <- Repo.get(BindingInstance, data.source_scope),
         %BindingInstance{} = target <- Repo.get(BindingInstance, data.scope_ref),
         true <- source.article_id == data.source_ref and target.article_id == data.target_ref,
         true <- target.community_ref == data.community_ref,
         true <-
           Repo.exists?(
             from(event in ArticleEvent,
               where:
                 event.operation_ref == ^meta.operation_ref and
                   event.article_id == ^data.source_ref,
               where:
                 event.after_snapshot_id == ^data.snapshot_ref and
                   event.actor_id == ^data.actor_id,
               where:
                 event.type == :publish and event.source_community_id == ^source.community_id,
               where:
                 (is_nil(event.before_snapshot_id) and ^data.occurrence_type == "publication") or
                   (not is_nil(event.before_snapshot_id) and ^data.occurrence_type == "edit")
             )
           ),
         %CommandReceipt{initiator_type: "user", initiator_key: actor} <-
           Repo.get_by(CommandReceipt, operation_ref: meta.operation_ref),
         true <- actor == Integer.to_string(data.actor_id),
         {:ok, :pass} <- lock_instances(mode, source, target) do
      source = Repo.get!(BindingInstance, source.id)
      target = Repo.get!(BindingInstance, target.id)

      case Repo.get(Relation, data.origin_ref) do
        nil ->
          {:ok, :terminated}

        %Relation{} = row ->
          if row.reference_type == :link and is_nil(row.source_binding_ref) and
               row.source_article_id == source.article_id and
               row.target_article_id == target.article_id and
               row.target_binding_ref == target.id and row.first_seen_at == meta.occurred_at and
               is_nil(source.closed_at) and is_nil(target.closed_at) and
               visible_pair?(source, target, data[:private_boundary]) and
               (mode == :write or (visible?(source, viewer) and visible?(target, viewer))) do
            {:ok, :current}
          else
            {:ok, :terminated}
          end
      end
    else
      _ -> {:error, :reference_scope_unverified}
    end
  end

  defp lock_instances(:read, _, _), do: {:ok, :pass}

  defp lock_instances(:write, source, target) do
    CMS.Articles.MutationLock.admit(
      [source.article_id, target.article_id],
      [source.community_id, target.community_id],
      :exclusive
    )
  end
end
