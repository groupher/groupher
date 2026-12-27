defmodule GroupherServer.Test.Subs.PostRecovery do
  @moduledoc """
  仅由联合用例外层事务装配，恢复凭据来自真实回收站命令。

      恢复回执 -> 新扫描身份 -> 原 P1 与原资格 -> 独立站内重验
  """

  use GroupherServer.EventHub, key: :isolated_subs_recovery, isolated: true, test_only: true

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias CMS.Model.{ArticleLifecycle, CommandReceipt}

  event(:isolated_post_recovered,
    required: [:source_event_id, :restore_ref, :lifecycle_version, :cursor],
    identity: [:source_event_id, :restore_ref, :cursor],
    compare: [:lifecycle_version],
    validator: :valid?,
    require_suboperation: true
  )

  listen([:isolated_post_recovered])

  @doc "只在联合用例显式声明的 registry 内消费恢复事实。"
  def registry! do
    EventHub.assemble_isolated!(
      [__MODULE__],
      [isolated_subs_recovery: :runner],
      [],
      %{instance: "meh-08", build: "recovery-test"}
    )
  end

  @doc "调用方在原恢复事务内传入同次命令的回执和真实原发生。"
  def register(root, receipt, version) do
    payload = %{
      source_event_id: root.id,
      restore_ref: receipt.operation_ref,
      lifecycle_version: version,
      cursor: "first"
    }

    persist(payload, receipt.inserted_at, root.id)
  end

  @doc false
  def valid?(payload) do
    Enum.all?([payload.source_event_id, payload.restore_ref], fn ref ->
      is_binary(ref) and Ecto.UUID.cast(ref) == {:ok, ref}
    end) and is_integer(payload.lifecycle_version) and payload.lifecycle_version > 0 and
      match?({:ok, _}, cursor(payload.cursor))
  end

  @doc false
  @impl true
  def handle(event, _) do
    payload = event.payload
    registry = PostPublicationJoint.registry!()

    with {:ok, root} <-
           EventHub.source_event(registry, payload.source_event_id, :post_first_visible, 1),
         {:ok, evidence} <- PostPublicationScan.locked_evidence(root),
         {:ok, :verified} <- verify_restore(event, evidence.fact),
         {:ok, :current} <- verify_version(payload.lifecycle_version, evidence),
         {:ok, cursor} <- cursor(payload.cursor),
         {:ok, domains} <- evidence.domain,
         {:ok, page} <-
           Subs.claim_post_page_in_transaction(
             registry,
             evidence.fact,
             Map.fetch!(domains, evidence.fact.community_ref),
             root.id,
             cursor
           ),
         {:ok, _} <- continue(event, page.next) do
      {:ok, :completed}
    else
      {:ok, :stale} ->
        {:ok, :completed}

      {:error, reason} when reason in [:event_conflict, :post_scan_conflict, :match_conflict] ->
        {:error, {:failed, reason}}

      _ ->
        {:error, {:retry, :recovery_unverified}}
    end
  end

  defp verify_restore(%{payload: payload, meta: meta}, fact) do
    with %CommandReceipt{} = receipt <-
           Repo.get_by(CommandReceipt, operation_ref: payload.restore_ref),
         true <- receipt.command == "article.restore",
         true <- receipt.confirmation["data"]["article_id"] == fact.target_ref,
         true <- receipt.confirmation["data"]["community_id"] == fact.community_id,
         true <- meta.occurred_at == receipt.inserted_at,
         true <- meta.operation_ref == receipt.operation_ref,
         true <- meta.suboperation_ref == payload.cursor do
      {:ok, :verified}
    else
      false -> {:error, :post_scan_conflict}
      nil -> {:error, :unverified_restore}
    end
  end

  defp verify_version(version, %{fact: fact, status: status}) do
    case Repo.get_by(ArticleLifecycle, article_id: fact.target_ref) do
      %{version: current} when current > version -> {:ok, :stale}
      %{version: ^version} when status == :terminated -> {:ok, :stale}
      %{version: ^version} when status == :public -> {:ok, :current}
      _ -> {:error, :unverified_restore}
    end
  end

  defp cursor("first"), do: {:ok, 0}

  defp cursor(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> {:ok, id}
      _ -> {:error, :invalid_cursor}
    end
  end

  defp cursor(_), do: {:error, :invalid_cursor}

  defp continue(_, nil), do: {:ok, :finished}

  defp continue(event, next) do
    persist(%{event.payload | cursor: Integer.to_string(next)}, event.meta.occurred_at, event.id)
  end

  defp persist(payload, time, parent) do
    meta = %EventHub.Meta{
      operation_ref: payload.restore_ref,
      occurred_at: time,
      causation_id: parent,
      suboperation_ref: payload.cursor
    }

    EventHub.persist(registry!(), :isolated_post_recovered, 1, payload, meta)
  end
end
