defmodule GroupherServer.Messaging.NotificationRequest do
  @moduledoc """
  消息中的请求定位仅用来查找当前请求，详情按资源现行权限返回。

      recipient and message -> request context -> current actor check -> projection
  """
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Outbox.Event
  alias Messaging.{NoticeContract, NotificationStore}

  @events NoticeContract.request_events()
  @actions NoticeContract.request_actions()

  @doc "从请求事件提取已核实的原资源和生命周期身份。"
  def capture(
        %Event{
          contract_version: 1,
          resource_id: id,
          data: %{
            "request_id" => id,
            "request_revision" => revision,
            "event_type" => event_type,
            "request_action" => action,
            "recipient_id" => recipient,
            "actor" => actor
          }
        } = event
      ) do
    with {:ok, ^id} <- Ecto.UUID.cast(id),
         true <- is_integer(recipient) and recipient > 0 and is_integer(revision) and revision > 0,
         {:ok, type, scope} <- request_scope(event),
         {:ok, lifecycle} <- enum(@events, event_type),
         {:ok, operation} <- operation(lifecycle, action),
         {:ok, actor_id} <- actor(actor, lifecycle) do
      {:ok,
       [
         %{
           recipient_id: recipient,
           actor_id: actor_id,
           scope: scope,
           source: {:request, type, id, revision, lifecycle, operation},
           occurred_at: event.inserted_at
         }
       ]}
    else
      _ -> {:error, :invalid_snapshot}
    end
  end

  def capture(_), do: {:error, :invalid_snapshot}

  defp request_scope(%Event{
         event: "community.admin_request",
         resource_type: "community_admin_request",
         resource_id: id,
         data: %{"request_type" => "community_admin", "community_ref" => ref}
       }) do
    case CMS.community_admin_request_scope(id, ref) do
      {:ok, community} -> {:ok, :community_admin, {:community, community}}
      _ -> {:error, :invalid_scope}
    end
  end

  defp request_scope(%Event{
         event: "article.co_author_request",
         resource_type: "article_co_author_request",
         resource_id: id,
         data: %{"request_type" => "article_co_author", "article_id" => article}
       }) do
    case CMS.article_co_author_request_scope(id, article) do
      {:ok, :shared} -> {:ok, :article_co_author, {:shared, 0}}
      _ -> {:error, :invalid_scope}
    end
  end

  defp request_scope(_), do: {:error, :invalid_scope}

  defp enum(options, value) do
    case Enum.find(options, &(to_string(&1) == value)) do
      nil -> {:error, :invalid_snapshot}
      item -> {:ok, item}
    end
  end

  defp operation(:created, action) when action in ["invite", "apply"], do: enum(@actions, action)
  defp operation(event, _) when event in [:decided, :cancelled, :expired], do: {:ok, :result}
  defp operation(_, _), do: {:error, :invalid_snapshot}

  defp actor(%{"type" => "user", "user_id" => id}, _) when is_integer(id) and id > 0 do
    {:ok, id}
  end

  defp actor(%{"type" => "system"}, :expired), do: {:ok, nil}
  defp actor(_, _), do: {:error, :invalid_snapshot}

  @doc "每次打开时重新取回账户、请求与当前资源。"
  def detail(recipient_id, message_id) do
    NotificationStore.request_detail(recipient_id, message_id, &authorize/2)
  end

  defp authorize(recipient_id, locator) do
    case Repo.get(User, recipient_id) do
      %User{} = actor -> current_request(actor, locator)
      nil -> {:error, :unavailable}
    end
  end

  defp current_request(actor, %{type: "community_admin", id: id, scope: {"community", scope}}) do
    CMS.community_admin_request_detail(id, scope, actor)
  end

  defp current_request(actor, %{type: "article_co_author", id: id, scope: {"shared", 0}}) do
    CMS.article_co_author_request_detail(id, actor)
  end

  defp current_request(_, _), do: {:error, :unavailable}
end
