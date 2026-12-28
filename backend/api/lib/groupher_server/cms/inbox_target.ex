defmodule GroupherServer.CMS.InboxTarget do
  @moduledoc """
  在当前收件人事务内将已授权的站内原发生映射到公开定位。
  事件、当前逻辑绑定和目标的公开 Gate 必须同时成立。

      authorized Notice -> original scope -> current Gate -> public target
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, EventHub, Repo}
  alias Accounts.Model.User
  alias CMS.Model.{BindingInstance, Comment}
  alias CMS.Interactions.Model.NoticeOrigin
  alias CMS.{FrontDesk, Tickets}

  @doc "只接收已经过站内来源授权的事实。"
  def read(%User{} = viewer, %{source: source} = row) when source in ["comment", "edit"] do
    require_transaction(fn ->
      with {:ok, data} <- comment_origin(viewer.id, row) do
        comment_notice_target(viewer, row.notice_id, data)
      end
    end)
  end

  def read(%User{} = viewer, %{source: "ticket"} = row) do
    require_transaction(fn ->
      with {:ok, data} <- ticket_origin(viewer.id, row),
           {:ok, community} <- community(viewer, data.scope_ref, data.ticket_ref, nil),
           ticket = data.ticket_ref,
           {:ok, targets} <- Tickets.public_activity_targets(community, [ticket]) do
        case targets do
          %{^ticket => %{title: title, url: url}} -> {:ok, %{title: title, url: url}}
          _ -> {:ok, %{}}
        end
      end
    end)
  end

  def read(%User{} = viewer, %{source: "interaction"} = row) do
    require_transaction(fn ->
      case Repo.get(NoticeOrigin, row.ref) do
        %NoticeOrigin{
          recipient_id: recipient,
          actor_id: actor,
          scope_ref: scope,
          removed_at: nil,
          erased_at: nil
        } = origin
        when recipient == viewer.id and scope == row.scope and actor == row.actor_id ->
          interaction_target(viewer, origin)

        _ ->
          {:error, :unavailable}
      end
    end)
  end

  defp require_transaction(read) do
    if Repo.in_transaction?(), do: read.(), else: {:error, :unavailable}
  end

  defp comment_notice_target(viewer, notice_id, %{source_thread: "doc"} = data) do
    CMS.Comments.DocNoticeAccess.detail(viewer, Map.put(data, :notice_id, notice_id))
  end

  defp comment_notice_target(viewer, notice_id, %{source_thread: thread} = data)
       when thread in ["blog", "changelog"] do
    thread = if thread == "blog", do: :blog, else: :changelog
    CMS.Comments.DocNoticeAccess.detail(viewer, Map.put(data, :notice_id, notice_id), thread)
  end

  defp comment_notice_target(viewer, _, data) do
    with {:ok, community} <-
           community(viewer, data.scope_ref, data.article_ref, data.physical_binding_id) do
      comment_target(viewer, community, data.article_ref, data.comment_id)
    end
  end

  defp comment_origin(recipient, row) do
    candidates =
      Repo.all(
        from(e in EventHub.Model.Event,
          where:
            e.type == "post_comment_noticed" and e.payload_version == 1 and
              fragment(
                "? @> ?",
                e.payload,
                ^%{
                  "recipient_id" => recipient,
                  "scope_ref" => row.scope,
                  "occurrence_ref" => row.ref
                }
              ),
          limit: 2
        )
      )

    with [record] <- candidates,
         {:ok, %{payload: data, meta: meta}} <-
           EventHub.verify_source(CMS.Comments.NoticeFact.registry!(), record),
         true <- data.actor_id == row.actor_id and data.recipient_id == recipient,
         true <- DateTime.compare(meta.occurred_at, row.fact_time) == :eq do
      {:ok, data}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp ticket_origin(recipient, row) do
    with [action, occurrence] <- String.split(row.ref, ":"),
         key = Jason.encode!([row.scope, action, occurrence, recipient]),
         %EventHub.Model.Event{} = record <-
           Repo.get_by(EventHub.Model.Event,
             type: "ticket_noticed",
             payload_version: 1,
             business_key: key
           ),
         {:ok, %{payload: data, meta: meta}} <-
           EventHub.verify_source(CMS.Tickets.NoticeFact.registry!(), record),
         true <- data.actor_id == row.actor_id and data.recipient_id == recipient,
         true <- DateTime.compare(meta.occurred_at, row.fact_time) == :eq do
      {:ok, data}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp community(viewer, scope, article, physical) do
    with %BindingInstance{article_id: ^article, closed_at: nil} = instance <-
           Repo.get(BindingInstance, scope),
         true <- is_nil(physical) or instance.physical_binding_id == physical do
      FrontDesk.community(instance.community_id, viewer, view: :dashboard)
    else
      _ -> {:error, :unavailable}
    end
  end

  # 无原社区的全局互动保留活动摘要。没有可证明的首选跳转。
  defp interaction_target(_, %{scope_type: :shared}), do: {:ok, %{}}

  defp interaction_target(viewer, %{scope_type: :binding} = origin) do
    with {:ok, community} <-
           community(viewer, origin.scope_ref, origin.article_ref, origin.binding_ref) do
      case origin.target_type do
        :article ->
          article_target(viewer, community, origin.article_ref)

        :comment ->
          case Integer.parse(origin.stable_target_ref) do
            {id, ""} when id > 0 -> comment_target(viewer, community, origin.article_ref, id)
            _ -> {:error, :unavailable}
          end
      end
    end
  end

  defp article_target(viewer, community, id) do
    with {:ok, article} <- FrontDesk.article_lite(id, viewer, community: community),
         {:ok, path} <- path(article, community) do
      {:ok, %{title: article.title, url: FrontDesk.article_url(path)}}
    end
  end

  defp comment_target(viewer, community, article_id, comment_id) do
    with %{article_id: ^article_id, inner_id: inner_id} <- Repo.get(Comment, comment_id),
         {:ok, article} <- FrontDesk.article_lite(article_id, viewer, community: community),
         {:ok, path} <- path(article, community),
         {:ok, %{article_id: ^article_id, comment_id: ^comment_id}} <-
           FrontDesk.comment(
             %{
               article: %{
                 community: community.slug,
                 thread: article.thread,
                 inner_id: article.inner_id
               },
               inner_id: inner_id
             },
             viewer,
             view: :identity
           ) do
      {:ok, %{title: article.title, url: FrontDesk.comment_url(path, inner_id)}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp path(%{inner_id: id} = article, community) when is_integer(id) and id > 0 do
    {:ok,
     %{community_slug: community.slug, thread: article.thread, inner_id: id, slug: article.slug}}
  end

  defp path(_, _), do: {:error, :unavailable}
end
