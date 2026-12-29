defmodule GroupherServer.CMS.Comments.DocNoticeWait do
  @moduledoc """
  跟踪尚未展示的 Doc、Blog 和 Changelog 直接提及。等待时固定原发生和可证的截止时间。

      原提及事实 -> 等待证据 -> 当前复核或原发生终止
  """

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Comments.{NoticeFact, NoticeOutbox}
  alias EventHub.{Meta, Model}

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc "登记实际等待，未确认原窗口时只保留原事实供对账。"
  def defer(%{payload: data} = origin, state) do
    case lookup(origin.id) do
      nil ->
        data = put_deadline(%{origin_ref: origin.id}, data, state)

        meta = %Meta{
          operation_ref: origin.meta.operation_ref,
          occurred_at: DateTime.utc_now(:second),
          suboperation_ref: origin.meta.suboperation_ref,
          causation_id: origin.id
        }

        registry = NoticeFact.registry!()

        with {:ok, waiting} <-
               EventHub.persist(registry, :doc_comment_notice_deferred, 1, data, meta),
             {:ok, _} <- NoticeOutbox.handoff_marker(registry, waiting) do
          window(origin, waiting)
        end

      waiting ->
        verify(origin, waiting)
    end
  end

  @doc "完整原证始终可处理，已确认历史不参加首次恢复期限。"
  def status(%{payload: %{source_thread: source}} = origin) when is_binary(source) do
    case lookup(origin.id) do
      nil -> {:ok, :initial}
      waiting -> verify(origin, waiting)
    end
  end

  def status(_), do: {:ok, :initial}

  defp lookup(id) do
    Repo.get_by(Model.Event,
      type: "doc_comment_notice_deferred",
      business_key: Jason.encode!([id])
    )
  end

  defp verify(origin, stored) do
    with {:ok, waiting} <-
           EventHub.source_event(
             NoticeFact.registry!(),
             stored.id,
             :doc_comment_notice_deferred,
             1
           ),
         true <-
           waiting.meta.causation_id == origin.id and waiting.payload.origin_ref == origin.id,
         true <- waiting.meta.operation_ref == origin.meta.operation_ref,
         true <- waiting.meta.suboperation_ref == origin.meta.suboperation_ref do
      window(origin, waiting)
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp window(origin, waiting) do
    cond do
      confirmed?(origin) -> {:ok, :history}
      is_nil(waiting.payload[:expires_at]) -> {:ok, :suspended}
      waiting.payload.expires_at <= now() -> {:ok, :expired}
      true -> {:ok, :recoverable}
    end
  end

  defp confirmed?(%{payload: data}) do
    type =
      if data.occurrence_ref == Integer.to_string(data.comment_id), do: "comment", else: "edit"

    Repo.exists?(
      from(n in "notice_facts",
        join: r in "notice_reasons",
        on: r.notice_id == n.id,
        where:
          n.recipient_id == ^data.recipient_id and n.scope_type == "binding" and
            n.scope_ref == ^data.scope_ref and n.occurrence_type == ^type and
            n.occurrence_ref == ^data.occurrence_ref and r.type == "mention" and
            r.instance_ref == ^data.relation_ref and not is_nil(r.confirmed_at)
      ),
      prefix: "messaging"
    )
  end

  if @test_build do
    defp put_deadline(data, %{source_thread: "doc"}, :hidden) do
      case Application.get_env(:groupher_server, :doc_mention_test_deadline) do
        nil -> data
        expires_at -> Map.put(data, :expires_at, expires_at)
      end
    end

    defp put_deadline(data, _, _), do: data

    defp now do
      Application.get_env(:groupher_server, :doc_mention_test_clock) ||
        DateTime.to_unix(DateTime.utc_now())
    end
  else
    defp put_deadline(data, _, _), do: data
    defp now, do: DateTime.to_unix(DateTime.utc_now())
  end
end
