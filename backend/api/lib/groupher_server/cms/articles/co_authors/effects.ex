defmodule GroupherServer.CMS.Articles.CoAuthors.Effects do
  @moduledoc """
  Writes durable notification intents for Article co-author requests.

      request command -> Outbox intent -> Messaging Notice after commit
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Model.{ArticleCoAuthorEvent, ArticleCoAuthorRequest}
  alias CMS.Outbox.DedupeKey

  @request_events [:created, :decided, :cancelled, :expired]

  @doc "原请求结束时推进原通知收件人的授权修订，再登记结果通知。"
  def request_closed(
        %ArticleCoAuthorRequest{status: event} = request,
        actor,
        recipients,
        owner,
        operation
      )
      when event in [:decided, :cancelled, :expired] do
    recipient = original_recipient(request, owner)

    with {:ok, :invalidated} <-
           Messaging.invalidate_inbox_access_in_transaction([recipient], DateTime.utc_now()) do
      enqueue_request_notice(request, event, actor, recipients, operation)
    end
  end

  @doc "冻结创建事件时，邀请通知对象，申请通知文章所有者。"
  def original_recipient(%ArticleCoAuthorRequest{type: :invite, subject_user_id: subject}, _),
    do: subject

  def original_recipient(%ArticleCoAuthorRequest{type: :apply}, %User{id: owner}), do: owner

  @doc "成员权限实际变化时，仅使有关联请求的成员自己的旧引用失效。"
  def member_permissions_changed(%{revision: revision}, %{revision: revision}, _subject) do
    {:ok, :unchanged}
  end

  def member_permissions_changed(before, _updated, subject) do
    before.article_id
    |> member_request_recipients(subject)
    |> invalidate_recipients()
  end

  @doc "移除或退出同时关闭待处理请求时，合并成员和终态的失效收件人。"
  def member_removed(article_id, subject, cancelled_requests, actor, owner, operation) do
    recipients =
      member_request_recipients(article_id, subject) ++
        Enum.map(cancelled_requests, &original_recipient(&1, owner))

    with {:ok, _} <- invalidate_recipients(recipients) do
      Enum.reduce_while(cancelled_requests, {:ok, :pass}, fn request, _ ->
        recipient = if actor.id == subject, do: request.created_by_id, else: subject

        case enqueue_request_notice(request, :cancelled, actor, [recipient], operation) do
          {:ok, _} -> {:cont, {:ok, :pass}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp member_request_recipients(article_id, subject) do
    if Repo.exists?(
         from(request in ArticleCoAuthorRequest,
           where: request.article_id == ^article_id and request.subject_user_id == ^subject
         )
       ) do
      [subject]
    else
      []
    end
  end

  defp invalidate_recipients([]), do: {:ok, :unchanged}

  defp invalidate_recipients(recipients) do
    Messaging.invalidate_inbox_access_in_transaction(recipients, DateTime.utc_now())
  end

  @doc "在原事务中登记待处理请求的创建通知。"
  def request_notice(
        %ArticleCoAuthorRequest{status: :pending} = request,
        :created,
        actor,
        recipients,
        operation_ref
      ) do
    enqueue_request_notice(request, :created, actor, recipients, operation_ref)
  end

  def request_notice(_, _, _, _, _), do: {:error, :invalid_article_co_author_effect}

  defp enqueue_request_notice(
         %ArticleCoAuthorRequest{} = request,
         event,
         actor,
         recipients,
         operation_ref
       )
       when event in @request_events and is_list(recipients) and is_binary(operation_ref) do
    with true <- Repo.in_transaction?(),
         {:ok, actor_data} <- actor_data(actor),
         true <- Enum.all?(recipients, &(is_integer(&1) and &1 > 0)) do
      recipients
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.reduce_while({:ok, []}, fn recipient, {:ok, sent} ->
        dedupe_key = DedupeKey.encode([request.id, request.revision, event, recipient])

        case CMS.Outbox.send(%{
               event: "article.co_author_request",
               worker: GroupherServer.Jobs.CMSOutboxArticleCoAuthor,
               resource_type: "article_co_author_request",
               resource_id: request.id,
               operation_ref: operation_ref,
               dedupe_key: dedupe_key,
               data: %{
                 article_id: request.article_id,
                 request_id: request.id,
                 request_revision: request.revision,
                 request_type: "article_co_author",
                 request_action: Atom.to_string(request.type),
                 event_type: Atom.to_string(event),
                 recipient_id: recipient,
                 actor: actor_data
               }
             }) do
          {:ok, intent} -> {:cont, {:ok, [intent | sent]}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      false -> {:error, :invalid_article_co_author_effect}
      {:error, _} = error -> error
    end
  end

  defp enqueue_request_notice(_, _, _, _, _), do: {:error, :invalid_article_co_author_effect}

  @doc "Records one immutable authorization event in the caller transaction."
  def record_event(attrs) when is_map(attrs) do
    with true <- Repo.in_transaction?(),
         {:ok, actor_type, actor_id} <- event_actor(Map.get(attrs, :actor)),
         attrs <-
           attrs
           |> Map.drop([:actor])
           |> Map.merge(%{
             actor_type: actor_type,
             actor_id: actor_id,
             occurred_at: Map.get(attrs, :occurred_at, DateTime.utc_now(:second))
           }),
         {:ok, event} <-
           %ArticleCoAuthorEvent{}
           |> ArticleCoAuthorEvent.changeset(attrs)
           |> Repo.insert() do
      {:ok, event}
    else
      false -> {:error, :transaction_required}
      {:error, _} = error -> error
    end
  end

  def record_event(_), do: {:error, :invalid_article_co_author_event}

  defp event_actor(%User{id: id}) when is_integer(id) and id > 0, do: {:ok, :user, id}
  defp event_actor(:system), do: {:ok, :system, nil}
  defp event_actor(_), do: {:error, :invalid_article_co_author_actor}

  defp actor_data(%User{id: id}) when is_integer(id) and id > 0 do
    {:ok, %{type: :user, user_id: id}}
  end

  defp actor_data(:system), do: {:ok, %{type: :system}}
  defp actor_data(_), do: {:error, :invalid_article_co_author_actor}
end
