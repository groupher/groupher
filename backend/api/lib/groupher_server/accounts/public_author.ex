defmodule GroupherServer.Accounts.PublicAuthor do
  @moduledoc """
  Projects a content author's public signature. Anonymous signatures are scoped
  to the originating installation and root article, including nested replies.

  Post 或 Comment 作者 -> PublicAuthor -> 根帖内公开署名
  """
  alias GroupherServer.Accounts
  alias Accounts.Model.User
  alias GroupherServerWeb.Endpoint

  @anonymous_avatar "https://static.groupher.com/icons/cmd/alien_user3.svg"

  @doc "返回所有匿名署名共用的头像资源。"
  def anonymous_avatar, do: @anonymous_avatar

  @doc "构建公开署名，匿名作者键限定在来源安装与根帖内。"
  def project(%User{type: :registered} = user, _installation, _root_article) do
    {:ok, Map.take(user, [:type, :nickname, :avatar, :login])}
  end

  def project(%User{type: :anonymous, id: id}, installation, root_article)
      when is_integer(id) and id > 0 and is_integer(installation) and installation > 0 and
             is_binary(root_article) do
    with {:ok, root_id} <- Ecto.UUID.dump(root_article) do
      anonymous_signature(id, installation, root_id)
    else
      :error -> {:error, :public_author_scope_missing}
    end
  end

  def project(_, _, _), do: {:error, :public_author_scope_missing}

  defp anonymous_signature(id, installation, root_article) do
    secret =
      Application.fetch_env!(:groupher_server, Endpoint) |> Keyword.fetch!(:secret_key_base)

    key = Plug.Crypto.KeyGenerator.generate(secret, "anonymous-public-author-v1")
    message = :erlang.term_to_binary({installation, root_article, id})
    signature = :crypto.mac(:hmac, :sha256, key, message)

    {:ok,
     %{
       type: :anonymous,
       nickname: "匿名",
       avatar: @anonymous_avatar,
       opaque_author_key: Base.url_encode64(signature, padding: false)
     }}
  end
end
