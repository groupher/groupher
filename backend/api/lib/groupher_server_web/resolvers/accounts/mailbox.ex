defmodule GroupherServerWeb.Resolvers.Accounts.Mailbox do
  @moduledoc """
  只从登录上下文读取收件人，交由账户门面查询或确认站内消息。

      GraphQL 登录上下文 -> Accounts 门面 -> 本人消息读写
  """

  alias GroupherServer.{Accounts, Pagi}

  def direct_preferences(_root, _args, %{context: %{cur_user: viewer}}) do
    Accounts.direct_preferences(viewer)
  end

  def update_direct_preferences(_root, %{command_id: command_id} = args, %{
        context: %{cur_user: viewer}
      }) do
    Accounts.update_direct_preferences(
      viewer,
      command_id,
      Map.take(args, [:enabled, :generation])
    )
  end

  def mailbox_status(_root, _args, %{context: %{cur_user: viewer}}) do
    Accounts.inbox_summary(viewer)
  end

  def mailbox_detail(_root, %{id: id}, %{context: %{cur_user: viewer}}) do
    Accounts.inbox_detail(viewer, id)
  end

  def mark_read(_root, %{reference: reference}, %{context: %{cur_user: viewer}}) do
    Accounts.confirm_inbox(viewer, reference)
  end

  def mark_read_all(_root, %{type: type, operation_ref: operation}, %{
        context: %{cur_user: viewer}
      }) do
    Accounts.confirm_all_inbox(viewer, type, operation)
  end

  def paged_mailbox_mentions(_root, args, %{context: %{cur_user: viewer}}) do
    page(viewer, :mention, args)
  end

  def paged_mailbox_notifications(_root, args, %{context: %{cur_user: viewer}}) do
    page(viewer, :notification, args)
  end

  defp page(viewer, stream, args) do
    with {:ok, position} <- Pagi.from_input(Map.get(args, :pagi, %{cursor: %{}})) do
      Accounts.inbox_page(viewer, stream, position)
    end
  end
end
