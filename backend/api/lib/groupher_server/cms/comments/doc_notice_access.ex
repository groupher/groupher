defmodule GroupherServer.CMS.Comments.DocNoticeAccess do
  @moduledoc """
  在收件人事务内重验已获原发生证明的 Doc 评论。原讨论属于同一个稳定 Doc，
  原社区和逻辑绑定必须仍连续。只在当前评论及父 Doc 通过公开 Gate 时给出定位。

      原 Doc 评论凭据 -> 当前讨论社区授权 -> 收件人可见详情
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Gate.Context.Scope
  alias CMS.Model.{BindingInstance, Comment, CommunityLifecycle}

  @doc "输入为上游已核准的原事实，返回可见项及每条事实的原社区版本。"
  def visible(viewer, facts), do: visible(viewer, facts, :doc)

  @doc "按调用方明确给出的 inline 提及线程核验原讨论。"
  def visible(%User{} = viewer, facts, thread)
      when is_list(facts) and length(facts) <= 500 and thread in [:doc, :blog, :changelog] do
    with true <- Repo.in_transaction?(),
         true <- Enum.all?(facts, &valid_fact?/1),
         {:ok, scopes, versions} <- scopes(facts),
         {:ok, :current} <- CMS.Articles.CoAuthors.Query.verify_community_versions(versions),
         {:ok, visible} <- visible_facts(viewer, facts, scopes, thread) do
      proof =
        Map.new(facts, fn fact ->
          instance = Map.fetch!(scopes, fact.scope_ref)
          {fact.notice_id, %{to_string(instance.community_id) => versions[instance.community_id]}}
        end)

      {:ok, MapSet.new(Map.keys(visible)), proof}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "已授权的单项回读返回父 Doc 的规范路径和实际评论锚点。"
  def detail(viewer, fact), do: detail(viewer, fact, :doc)

  @doc "按原线程重新读取可见评论的规范定位。"
  def detail(%User{} = viewer, fact, thread) when thread in [:doc, :blog, :changelog] do
    with {:ok, allowed, proof} <- visible(viewer, [fact], thread),
         true <- MapSet.member?(allowed, fact.notice_id),
         %BindingInstance{community_id: community_id} <- Repo.get(BindingInstance, fact.scope_ref),
         {:ok, community} <- CMS.FrontDesk.community(community_id, viewer, view: :dashboard),
         {:ok, %{thread: ^thread, inner_id: inner_id} = article} when is_integer(inner_id) <-
           CMS.FrontDesk.article_lite(fact.article_ref, viewer, community: community),
         %Comment{inner_id: comment_inner_id} <- Repo.get(Comment, fact.comment_id),
         url when is_binary(url) <-
           CMS.FrontDesk.comment_url(
             %{
               community_slug: community.slug,
               thread: thread,
               inner_id: inner_id,
               slug: article.slug
             },
             comment_inner_id
           ),
         {:ok, :current} <-
           CMS.Articles.CoAuthors.Query.verify_community_versions(
             Map.new(proof[fact.notice_id], fn {id, version} ->
               {String.to_integer(id), version}
             end)
           ) do
      {:ok, %{title: article.title, url: url}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp valid_fact?(%{
         notice_id: notice,
         comment_id: comment,
         actor_id: actor,
         scope_ref: scope,
         article_ref: article,
         community_ref: community,
         physical_binding_id: binding
       }) do
    Enum.all?([notice, comment, actor, scope, binding], &(is_integer(&1) and &1 > 0)) and
      Ecto.UUID.cast(article) == {:ok, article} and is_binary(community) and community != ""
  end

  defp valid_fact?(_), do: false

  defp scopes(facts) do
    ids = Enum.uniq(Enum.map(facts, & &1.scope_ref))

    rows =
      Repo.all(
        from(i in BindingInstance,
          join: l in CommunityLifecycle,
          on: l.community_id == i.community_id,
          where: i.id in ^ids,
          select: {i, l.version}
        )
      )

    scopes = Map.new(rows, fn {i, _} -> {i.id, i} end)
    versions = Map.new(rows, fn {i, version} -> {i.community_id, version} end)

    if Enum.all?(facts, &matches_scope?(&1, scopes[&1.scope_ref])) do
      {:ok, scopes, versions}
    else
      {:error, :unavailable}
    end
  end

  defp matches_scope?(fact, %BindingInstance{} = scope) do
    scope.article_id == fact.article_ref and scope.community_ref == fact.community_ref and
      scope.physical_binding_id == fact.physical_binding_id
  end

  defp matches_scope?(_, _), do: false

  defp visible_facts(viewer, facts, scopes, thread) do
    facts
    |> Enum.reject(fn fact -> not is_nil(scopes[fact.scope_ref].closed_at) end)
    |> Enum.group_by(fn fact -> scopes[fact.scope_ref].community_id end)
    |> Enum.reduce_while({:ok, %{}}, fn {community_id, group}, {:ok, acc} ->
      case gate(viewer, community_id, group, scopes, thread) do
        {:ok, visible} -> {:cont, {:ok, Map.merge(acc, visible)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp gate(viewer, community_id, group, scopes, thread) do
    context = Scope.Comment.for_thread(thread, community_id: community_id)

    types = %{
      notice: :integer,
      comment: :integer,
      actor: :integer,
      article: Ecto.UUID,
      binding: :integer
    }

    keys =
      Enum.map(group, fn fact ->
        %{
          notice: fact.notice_id,
          comment: fact.comment_id,
          actor: fact.actor_id,
          article: fact.article_ref,
          binding: scopes[fact.scope_ref].physical_binding_id
        }
      end)

    with %Ecto.Query{} = viewer_gate <- CMS.Gate.scope(Comment, viewer, :read, context),
         %Ecto.Query{} = public_gate <- CMS.Gate.scope(Comment, nil, :read, context) do
      query =
        from([c, gate_comment_binding: binding, gate_comment_lifecycle: life] in viewer_gate,
          join: k in values(keys, types),
          on:
            k.comment == c.id and k.actor == c.author_id and k.article == c.article_id and
              k.binding == binding.id,
          where:
            life.state == :visible and c.id in subquery(from(p in public_gate, select: p.id)),
          select: {k.notice, c.id}
        )

      {:ok, Map.new(Repo.all(query))}
    else
      _ -> {:error, :unavailable}
    end
  end
end
