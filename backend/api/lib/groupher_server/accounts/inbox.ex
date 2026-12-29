defmodule GroupherServer.Accounts.Inbox do
  @moduledoc """
  以当前登录用户为唯一收件人，委托 Messaging 读写站内消息。

      登录用户 -> Accounts.Inbox -> Messaging 当前授权与读写
  """

  alias GroupherServer.{Accounts, Messaging, Pagi}
  alias Accounts.Model.User
  alias Pagi.Params.Cursor
  alias Helper.ORM.Pagi.Config, as: PagiConfig

  @doc """
  查询本人站内直接通知设置。首次设置前默认启用，代次为 0。

  ## Examples

      {:ok, %{enabled: enabled, generation: generation}} = Inbox.direct_preferences(viewer)
  """
  def direct_preferences(%User{} = viewer), do: Messaging.direct_preferences(viewer)

  @doc """
  按本人设置版本提交，重试复用命令身份。

  ## Examples

      {:ok, %{generation: generation}} = Inbox.direct_preferences(viewer)
      Inbox.update_direct_preferences(viewer, command_id, %{enabled: false, generation: generation})
  """
  def update_direct_preferences(%User{} = viewer, command_id, params) do
    with {:ok, result} <- Messaging.update_direct_preferences(viewer, command_id, params) do
      {:ok, %{enabled: result["enabled"], generation: result["generation"]}}
    end
  end

  @doc """
  读取本人当前授权覆盖的未读摘要。

  ## Examples

      Inbox.summary(viewer)
  """
  def summary(%User{id: id}), do: Messaging.inbox_summary(id)

  @doc """
  读取本人展示的当前授权详情。

  ## Examples

      Inbox.detail(viewer, display_id)
  """
  def detail(%User{id: id}, display), do: Messaging.inbox_detail(id, display)

  @doc """
  按分类和服务端游标读取本人消息。

  ## Examples

      Inbox.page(viewer, :notification, %Cursor{first: 10})
  """
  def page(%User{id: id}, stream, %Cursor{} = cursor) do
    config = %{PagiConfig.default() | api: :cursor}

    case Pagi.validate(cursor, config, false) do
      {:ok, %Cursor{first: first, after: after_cursor}} ->
        Messaging.inbox_page(id, stream, first, after_cursor)

      {:error, _} = error ->
        error
    end
  end

  def page(_, _, _), do: {:error, Pagi.invalid_config_context()}

  @doc """
  确认签发给本人的原阅读引用。

  ## Examples

      Inbox.confirm(viewer, entry.read_ref)
  """
  def confirm(%User{id: id}, reference), do: Messaging.confirm_inbox(id, reference)

  @doc """
  以稳定操作编号发起或续作本人分类的批量标读。

  ## Examples

      Inbox.all(viewer, :notification, operation_ref)
  """
  def all(%User{id: id}, stream, operation) do
    Messaging.confirm_all_inbox(id, stream, operation)
  end
end
