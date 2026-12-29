defmodule GroupherServer.CMS.RequestDelivery do
  @moduledoc """
  原请求按收件人交付。终态收回旧创建，再独立核实结果资格。

      原请求事件 -> 收件人锁 -> 原事实复核 -> Messaging
  """

  use GroupherServer.EventHub, key: :cms_request_notice, isolated: true, test_only: true

  listen([:cms_request_recorded])

  @impl true
  def work_keys(event), do: [{:target, {:user, [event.payload.recipient_id]}}]

  if Application.compile_env(:groupher_server, :env) == :test do
    import Ecto.Query
    alias GroupherServer.{Accounts, CMS, EventHub, Messaging, Repo}
    alias Accounts.Model.User
    alias CMS.RequestFacts

    @impl true
    def handle(%EventHub.Event{type: :cms_request_recorded, payload: data} = event, callback) do
      with true <- RequestFacts.enabled?() and Repo.in_transaction?(),
           true <- callback.item_key == Jason.encode!([:target, :user, [data.recipient_id]]),
           {:ok, original} <- creations(data),
           recipients =
             Enum.sort(
               Enum.uniq([data.recipient_id | Enum.map(original, & &1.payload["recipient_id"])])
             ),
           ^recipients <- lock(recipients),
           {:ok, %{fact: fact, state: state}} <- RequestFacts.source(event.id),
           true <- fact.recipient_id == data.recipient_id,
           {:ok, _} <- retire_creations(original),
           {:ok, _} <- Messaging.record_request_fact_in_transaction(fact, state) do
        {:ok, :completed}
      else
        {:error, :invalid_request_fact} -> {:error, {:failed, :invalid_request_fact}}
        {:error, _} -> {:error, {:retry, :request_inbox_unavailable}}
        _ -> {:error, {:failed, :invalid_request_fact}}
      end
    end

    defp creations(%{event_type: "created"}), do: {:ok, []}

    defp creations(data) do
      rows =
        Repo.all(
          from(e in EventHub.Model.Event,
            where:
              e.type == "cms_request_recorded" and
                e.payload["request_type"] == ^data.request_type and
                e.payload["request_id"] == ^data.request_id and
                e.payload["event_type"] == "created"
          )
        )

      if rows == [], do: {:error, :request_source_unavailable}, else: {:ok, rows}
    end

    defp lock(ids) do
      Repo.all(
        from(u in User,
          where: u.id in ^ids,
          order_by: u.id,
          lock: "FOR NO KEY UPDATE",
          select: u.id
        )
      )
    end

    defp retire_creations(original) do
      Enum.reduce_while(original, {:ok, :checked}, fn event, _ ->
        with {:ok, %{state: :superseded, fact: fact}} <- RequestFacts.source(event.id),
             {:ok, _} <- Messaging.record_request_fact_in_transaction(fact, :superseded) do
          {:cont, {:ok, :checked}}
        else
          {:error, _} = error -> {:halt, error}
          _ -> {:halt, {:error, :invalid_request_fact}}
        end
      end)
    end
  else
    @impl true
    def handle(_, _), do: {:error, {:failed, :request_facts_disabled}}
  end
end
