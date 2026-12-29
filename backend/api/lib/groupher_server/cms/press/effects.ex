defmodule GroupherServer.CMS.Press.Effects do
  @moduledoc """
  Records rebuildable Press projection effects inside the config transaction.

      Press config transaction
        -> Press.Effects
        -> CMS Outbox
        -> Press invalidation Worker
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Press.Invalidation
  alias CMS.Model.Community
  alias CMS.Outbox.{DedupeKey, Event}

  @doc "Records one versioned Press cache-invalidation intent in the caller's transaction."
  @spec enqueue_invalidation(Community.t(), Ecto.UUID.t()) ::
          {:ok, CMS.Outbox.Event.t()} | {:error, term()}
  def enqueue_invalidation(%Community{id: community_id, slug: slug}, operation_ref)
      when is_integer(community_id) and is_binary(operation_ref) do
    case Invalidation.target() do
      {:ok, target} ->
        enqueue(community_id, operation_ref, %{slug: slug, target: target})

      {:error, :press_target_unavailable} ->
        enqueue(community_id, operation_ref, %{slug: slug, target: "disabled"})
    end
  end

  @doc "在原事实事务内登记冻结的 Press 目标及同一 Outbox 唤醒。"
  def handoff(%Community{id: id, slug: slug}, operation_ref)
      when is_integer(id) and is_binary(slug) and is_binary(operation_ref) do
    with {:ok, target} <- Invalidation.target(),
         {:ok, event} <- enqueue(id, operation_ref, %{slug: slug, target: target}),
         {:ok, _} <- Jobs.require_press_invalidation(event.id) do
      {:ok, event}
    end
  end

  @doc "逐项确认前核对原社区、冻结目标及真实唤醒。"
  def verify_handoff(%Community{id: id, slug: slug}, ref) do
    key = DedupeKey.encode([id, ref])

    with true <- Repo.in_transaction?(),
         {:ok, target} <- Invalidation.target(),
         %Event{data: %{"slug" => ^slug, "target" => ^target}} = intent <-
           Repo.one(
             from(e in Event,
               where:
                 e.event == "press.config_invalidation" and e.resource_type == "community" and
                   e.resource_id == ^to_string(id) and e.operation_ref == ^ref and
                   e.dedupe_key == ^key and
                   e.worker == "GroupherServer.Jobs.CMSOutboxPress" and e.status == :waiting and
                   not e.wakeup_pending and e.contract_version == 1,
               lock: "FOR UPDATE"
             )
           ),
         true <- Jobs.press_invalidation_registered?(intent.id) do
      {:ok, :registered}
    else
      _ -> {:error, :handoff_unverified}
    end
  end

  @doc "锁内核对失败的配置失效目标。仅允许原社区和原服务，禁用态不补发。"
  def validate_recovery_event(
        %Event{
          event: "press.config_invalidation",
          resource_type: "community",
          data: %{"slug" => slug, "target" => target}
        } = event
      ) do
    with true <- Repo.in_transaction?(),
         {id, ""} when id > 0 <- Integer.parse(event.resource_id),
         true <- event.resource_id == to_string(id),
         true <- event.dedupe_key == DedupeKey.encode([id, event.operation_ref]),
         %Community{slug: ^slug} <-
           Repo.one(from(c in Community, where: c.id == ^id, lock: "FOR SHARE")),
         {:ok, ^target} <- Invalidation.target() do
      {:ok, :pass}
    else
      _ -> {:error, :press_target_changed}
    end
  end

  def validate_recovery_event(_), do: {:error, :press_target_changed}

  defp enqueue(community_id, operation_ref, data) do
    CMS.Outbox.send(%{
      event: "press.config_invalidation",
      worker: GroupherServer.Jobs.CMSOutboxPress,
      resource_type: "community",
      resource_id: community_id,
      operation_ref: operation_ref,
      contract_version: 1,
      dedupe_key: DedupeKey.encode([community_id, operation_ref]),
      data: data
    })
  end

  @doc "Projects immutable business fields for duplicate Outbox comparison."
  def payload_projection(event, data) do
    case event do
      "press.cache_invalidation" when data == %{} ->
        {:ok, %{}}

      "press.config_invalidation" ->
        case data do
          %{"slug" => slug, "target" => target}
          when map_size(data) == 2 and
                 is_binary(slug) and byte_size(slug) > 0 and is_binary(target) and
                 (target == "disabled" or byte_size(target) == 64) ->
            {:ok, data}

          _ ->
            {:error, :invalid_press_target}
        end

      _ ->
        {:error, {:outbox_event_owner_missing, event}}
    end
  end
end
