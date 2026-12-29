defmodule GroupherServer.CMS.Outbox.InteractionRecovery do
  @moduledoc """
  由当前系统管理员定向重投终态失败的互动工作，开启新的领取令牌并记录原失败代次。

      Root Passport -> failed generation -> retry audit + pending work
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Passport, Repo}
  alias Accounts.Model.User
  alias CMS.Interactions.Model.{ConsumerRetry, ConsumerProgress, ConsumerTodo}
  alias CMS.Outbox.{InteractionProgress, InteractionQueue}

  @doc "按工作类别、身份及原失败代次重投，同一个重投意图幂等。"
  def retry(kind, id, generation, %User{} = actor, reason)
      when kind in [:todo, :progress] and is_integer(id) and id > 0 and
             is_integer(generation) and generation > 0 and is_binary(reason) do
    Repo.transact_result(fn ->
      with {:ok, true} <- Passport.system_root?(actor.id),
           true <- String.valid?(reason) and String.trim(reason) != "" do
        requeue(kind, id, generation, actor, reason)
      else
        {:ok, false} -> {:error, :permission_denied}
        false -> {:error, :interaction_retry_reason_required}
        {:error, _} = error -> error
      end
    end)
  end

  def retry(_kind, _id, _generation, _actor, _reason), do: {:error, :invalid_interaction_retry}

  defp requeue(kind, id, generation, actor, reason) do
    schema = if kind == :todo, do: ConsumerTodo, else: ConsumerProgress
    row = Repo.one(from(w in schema, where: w.id == ^id, lock: "FOR UPDATE"))
    keys = %{work_type: Atom.to_string(kind), work_id: id, generation: generation}

    case {row, Repo.get_by(ConsumerRetry, keys)} do
      {_, %ConsumerRetry{} = retry} ->
        {:ok, %{outcome: :already_retried, retry: retry}}

      {nil, nil} ->
        {:error, :interaction_work_not_found}

      {work, nil} ->
        with {:ok, _} <- reset(kind, id, generation),
             {:ok, retry} <-
               Repo.insert(
                 struct(
                   ConsumerRetry,
                   Map.merge(keys, %{
                     consumer: work.consumer,
                     target_ref: work.target_ref,
                     event_ref: Map.get(work, :event_id),
                     actor_ref: actor.id,
                     operation_ref: Ecto.UUID.generate(),
                     reason: reason
                   })
                 )
               ) do
          {:ok, %{outcome: :requeued, retry: retry}}
        end
    end
  end

  defp reset(:todo, id, generation), do: InteractionQueue.retry_failed(id, generation)
  defp reset(:progress, id, generation), do: InteractionProgress.retry_failed(id, generation)
end
