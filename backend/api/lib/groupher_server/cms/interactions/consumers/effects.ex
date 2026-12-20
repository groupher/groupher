defmodule GroupherServer.CMS.Interactions.Consumers.Effects do
  @moduledoc """
  按角色批量领取互动副作用；每个领域效果与对应待办确认保持独立事务。

      Ticket / Achievement / Notification Todo -> owning effect -> confirmation
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.{Events, Gate, Model.Article}
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Outbox.InteractionQueue

  @doc "运行有界副作用批次，坏目标不阻断其他效果。"
  def run(role) when role in [:ticket, :achievement, :notification] do
    consumer = Atom.to_string(role)

    with {:ok, _} <- InteractionQueue.recover(consumer),
         {:ok, claims} <- InteractionQueue.claim(consumer, 100) do
      work = group(role, claims)
      {:ok, Enum.map(work, &consume(role, &1))}
    end
  end

  defp group(:ticket, claims) do
    ids = Enum.map(claims, & &1.event_id)

    events =
      Repo.all(from(e in InteractionEvent, where: e.id in ^ids))
      |> Map.new(&{&1.id, &1.identity_ref})

    claims |> Enum.group_by(&{&1.target_ref, Map.get(events, &1.event_id)}) |> Map.values()
  end

  defp group(_role, claims), do: Enum.map(claims, &[&1])

  defp consume(role, claims) do
    result =
      try do
        Repo.transact_result(fn ->
          lock_effect_identities(claims, role)

          with {:ok, current} <- InteractionQueue.lock_batch(claims),
               {:ok, event} <- source(hd(current)),
               {:ok, outcome} <- deliver(role, event),
               status = if(outcome == :terminated, do: :terminated, else: :done),
               {:ok, _} <- InteractionQueue.confirm_batch(current, status) do
            {:ok, outcome}
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_effect_sql_failure}
      end

    case result do
      {:ok, outcome} -> outcome
      {:error, reason} -> Enum.map(claims, &InteractionQueue.fail(&1, reason))
    end
  end

  defp lock_effect_identities(claims, role) do
    ids = Enum.map(claims, & &1.event_id)

    users =
      Repo.all(
        from(e in InteractionEvent,
          where: e.id in ^ids,
          select: {e.identity_ref, e.author_user_ref}
        )
      )
      |> Enum.flat_map(fn {actor, author} -> [actor, author] end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    identities = from(u in User, where: u.id in ^users, order_by: u.id, select: u.id)

    if role in [:achievement, :notification] do
      Repo.all(from(u in identities, lock: "FOR UPDATE"))
    else
      Repo.all(from(u in identities, lock: "FOR KEY SHARE"))
    end
  end

  defp source(claim) do
    case Repo.one(from(e in InteractionEvent, where: e.id == ^claim.event_id, lock: "FOR UPDATE")) do
      nil -> {:error, :interaction_effect_source_missing}
      event -> {:ok, event}
    end
  end

  defp deliver(:ticket, event) do
    case Repo.get(Article, event.article_ref) do
      nil ->
        {:ok, :terminated}

      article ->
        CMS.Tickets.InteractionIntents.source_changed(
          article,
          event.identity_ref,
          event.operation_ref
        )
    end
  end

  defp deliver(:achievement, %InteractionEvent{action: :add, author_user_ref: recipient})
       when is_integer(recipient) do
    case Repo.get(User, recipient) do
      nil -> {:ok, :terminated}
      author -> Accounts.achievements_achieve(author, :inc, :upvote)
    end
  end

  defp deliver(:achievement, _event), do: {:ok, :terminated}

  defp deliver(
         :notification,
         %InteractionEvent{action: :add, target_type: :article, article_thread: "post"} = event
       ) do
    with {:ok, context} <- notification_context(event) do
      notify(context, event)
    end
  end

  defp deliver(:notification, _event), do: {:ok, :terminated}

  defp notification_context(event)
       when is_nil(event.identity_ref) or is_nil(event.author_user_ref) or
              is_nil(event.binding_ref) or is_nil(event.community_ref),
       do: {:ok, :unavailable}

  defp notification_context(event) do
    scope = Gate.scope(Article, nil, :read, CMS.Gate.Context.Scope.Article.public(:post))

    query =
      from(
        [
          article,
          gate_article_binding: binding,
          gate_community: community,
          gate_article_public: head
        ] in scope,
        join: actor in User,
        on: actor.id == ^event.identity_ref,
        join: recipient in User,
        on: recipient.id == ^event.author_user_ref,
        left_join: dashboard in assoc(community, :dashboard),
        where:
          article.id == ^event.article_ref and binding.id == ^event.binding_ref and
            binding.community_id == ^event.community_ref,
        select: {article, community, dashboard, actor, recipient.id, head.title}
      )

    case Repo.one(query) do
      nil ->
        {:ok, :unavailable}

      {article, community, dashboard, actor, recipient, title} ->
        post = %{
          article
          | community: %{community | dashboard: dashboard},
            author: %CMS.Model.Author{user_id: recipient},
            title: title
        }

        {:ok, {post, actor}}
    end
  end

  defp notify(:unavailable, _event), do: {:ok, :terminated}

  defp notify({%Article{author: %{user_id: id}} = post, %{id: id} = actor}, _event) do
    Events.emit(:subscribe_community, %{target: post.community, user: actor})
  end

  defp notify({post, actor}, event) do
    with {:ok, _} <-
           Events.Notify.post_upvote(post, actor, "interaction:#{event.id}:notification"),
         {:ok, _} <- Events.emit(:subscribe_community, %{target: post.community, user: actor}) do
      {:ok, :delivered}
    else
      {:error, %GroupherServer.ErrorCat.Error{reason: :thread_not_visible}} -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end
end
