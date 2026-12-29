defmodule GroupherServer.CMS.DirectEmailAccess do
  @moduledoc """
  直接邮件复用原来源核验与 Gate。只核验当前投递理由，不依赖站内已确认成员。

      直接邮件理由 -> 原发生核验 -> 收件人 Gate -> 投递资格
  """

  alias GroupherServer.{CMS, Messaging, Repo}
  alias CMS.Articles.{EditMention, PostInboxAccess}
  alias CMS.Comments.NoticeAccess

  @doc "根据原编辑事件判别文章或评论，禁止用其他理由代替当前授权。"
  def verify(recipient, %{notice_id: id, occurrence: {type, _}} = row) do
    with true <- Repo.in_transaction?(),
         {:ok, article_ids} <- EditMention.inbox_notice_ids(recipient, [row]),
         article? = MapSet.member?(article_ids, id),
         {:ok, {generation, generation}} <-
           Messaging.email_source_channel_in_transaction(recipient, source(row, article?)),
         true <- generation == row.generation,
         {:ok, visible} <- visible(recipient, row, type, article?),
         true <- MapSet.member?(visible, id) do
      {:ok, :eligible}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp source(%{scope: {_, scope}, reasons: [{"mention", ref, _}]}, true) do
    {:mention, ref, scope}
  end

  defp source(
         %{scope: {_, scope}, occurrence: {"publication", _}, reasons: [{"mention", ref, _}]},
         false
       ) do
    {:mention, ref, scope}
  end

  defp source(%{scope: {_, scope}, occurrence: {_, occurrence}}, false) do
    {:comment, occurrence, scope}
  end

  defp visible(recipient, row, _, true) do
    with {:ok, {ids, _, _}} <- EditMention.proofs(recipient, [row], nil), do: {:ok, ids}
  end

  defp visible(recipient, row, "publication", false) do
    with {:ok, {ids, _, _}} <- PostInboxAccess.proofs(recipient, [row]), do: {:ok, ids}
  end

  defp visible(recipient, row, _, false) do
    with {:ok, ids, _} <- NoticeAccess.email_visible(recipient, row), do: {:ok, ids}
  end
end
