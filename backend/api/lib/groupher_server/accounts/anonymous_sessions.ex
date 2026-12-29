defmodule GroupherServer.Accounts.AnonymousSessions do
  @moduledoc """
  Owns installation-scoped anonymous posting credentials. Installation admission
  precedes this boundary. A locked installation serializes initial registration;
  the session row serializes rotation and revocation. Only digests are persisted.

  Widget 投稿 -> Accounts 校验安装及续期摘要 -> 匿名作者和会话
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo, RequestActor}
  alias Accounts.Model.{AnonymousSession, User}
  alias CMS.Model.CommunityWidget
  alias RequestActor.Evidence.AnonymousSubmission
  alias GroupherServerWeb.Endpoint

  @audience "widget-submission"
  @access_ttl 300
  @session_ttl 30 * 86400

  @doc "在允许的安装上首签，匹配同一首签证明时重放已有会话。"
  def issue(installation, %{"initialKey" => initial, "secret" => secret, "issuedAt" => issued_at})
      when is_integer(issued_at) do
    with {:ok, initial} <- digest(initial),
         {:ok, secret} <- digest(secret),
         true <- abs(System.system_time(:second) - issued_at) <= @access_ttl do
      Repo.transaction(fn ->
        lock_installation!(installation)

        case Repo.get_by(AnonymousSession, widget_id: installation.id, initial_digest: initial) do
          nil ->
            user =
              %User{type: :anonymous}
              |> User.changeset(%{
                login:
                  "anon_" <> Base.url_encode64(:crypto.strong_rand_bytes(15), padding: false),
                nickname: "匿名",
                avatar: Accounts.PublicAuthor.anonymous_avatar()
              })
              |> Repo.insert!()

            %AnonymousSession{
              user_id: user.id,
              widget_id: installation.id,
              initial_digest: initial,
              refresh_digest: secret,
              partition_key: Ecto.UUID.generate(),
              expires_at: DateTime.add(now(), @session_ttl)
            }
            |> Repo.insert!()
            |> receipt(installation)

          session ->
            if active?(session) and session.generation == 0 and
                 matches?(session.refresh_digest, secret) do
              receipt(session, installation)
            else
              Repo.rollback(:credential_conflict)
            end
        end
      end)
    else
      _ -> {:error, :invalid_credential}
    end
  end

  def issue(_, _), do: {:error, :invalid_credential}

  @doc "验证当前续期秘密与代数，持锁轮换并识别同一次重试。"
  def rotate(installation, %{
        "sessionId" => id,
        "generation" => generation,
        "rotationId" => rotation,
        "secret" => old,
        "nextSecret" => next
      })
      when is_integer(generation) and generation >= 0 do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, rotation} <- Ecto.UUID.cast(rotation),
         {:ok, old} <- digest(old),
         {:ok, next} <- digest(next),
         false <- matches?(old, next) do
      Repo.transaction(fn ->
        lock_installation!(installation)
        session = lock_session!(installation.id, id)
        unless active?(session), do: Repo.rollback(:invalid_credential)

        cond do
          session.generation == generation and matches?(session.refresh_digest, old) ->
            session
            |> Ecto.Changeset.change(
              refresh_digest: next,
              generation: generation + 1,
              rotation_id: rotation
            )
            |> Repo.update!()
            |> receipt(installation)

          session.generation == generation + 1 and session.rotation_id == rotation and
              matches?(session.refresh_digest, next) ->
            receipt(session, installation)

          true ->
            Repo.rollback(:credential_conflict)
        end
      end)
    else
      _ -> {:error, :invalid_credential}
    end
  end

  def rotate(_, _), do: {:error, :invalid_credential}

  @doc "验证续期秘密并撤销该安装下的投稿会话。"
  def revoke(installation, %{"sessionId" => id, "secret" => secret}) do
    with {:ok, id} <- Ecto.UUID.cast(id), {:ok, secret} <- digest(secret) do
      Repo.transaction(fn ->
        session = lock_session!(installation.id, id)
        unless matches?(session.refresh_digest, secret), do: Repo.rollback(:invalid_credential)

        unless session.revoked_at do
          Repo.update!(Ecto.Changeset.change(session, revoked_at: now()))
        end

        %{revoked: true}
      end)
    else
      _ -> {:error, :invalid_credential}
    end
  end

  def revoke(_, _), do: {:error, :invalid_credential}

  @doc "验证访问凭据的签名、安装和会话有效状态。"
  def verify(installation, token), do: verify(installation, token, false)

  @doc "在发布事务中按需锁定已验证会话，协调撤销与提交。"
  def verify(installation, token, lock?) when is_binary(token) do
    with {:ok, {@audience, public_id, id}} <-
           Phoenix.Token.verify(Endpoint, @audience, token, max_age: @access_ttl),
         true <- public_id == installation.public_id,
         %AnonymousSession{user: %User{type: :anonymous} = author} = session <-
           read_session(installation.id, id, lock?),
         true <- active?(session) do
      {:ok, %AnonymousSubmission{author: author, session: session, installation: installation}}
    else
      _ -> {:error, :invalid_credential}
    end
  end

  def verify(_, _, _), do: {:error, :invalid_credential}

  defp read_session(installation_id, id, lock?) do
    query =
      from(s in AnonymousSession,
        join: u in assoc(s, :user),
        where: s.id == ^id and s.widget_id == ^installation_id,
        preload: [user: u]
      )

    if lock?, do: Repo.one(lock(query, "FOR SHARE")), else: Repo.one(query)
  end

  defp lock_installation!(installation) do
    unless Repo.one(
             from(w in CommunityWidget,
               where:
                 w.id == ^installation.id and w.enabled and
                   w.public_id == ^installation.public_id and
                   w.community_id == ^installation.community_id,
               lock: "FOR UPDATE"
             )
           ) do
      Repo.rollback(:invalid_credential)
    end
  end

  defp lock_session!(widget_id, id) do
    Repo.one(
      from(s in AnonymousSession,
        where: s.widget_id == ^widget_id and s.id == ^id,
        lock: "FOR UPDATE"
      )
    ) ||
      Repo.rollback(:invalid_credential)
  end

  defp digest(encoded) when is_binary(encoded) and byte_size(encoded) == 43 do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, raw} when byte_size(raw) == 32 -> {:ok, :crypto.hash(:sha256, raw)}
      _ -> {:error, :invalid_credential}
    end
  end

  defp digest(_), do: {:error, :invalid_credential}
  defp matches?(left, right), do: Plug.Crypto.secure_compare(left, right)
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp active?(session) do
    is_nil(session.revoked_at) and DateTime.after?(session.expires_at, now())
  end

  @doc "撤销该安装下所有仍可使用的匿名会话。"
  def revoke_installation(id) do
    {count, _} =
      Repo.update_all(
        from(s in AnonymousSession, where: s.widget_id == ^id and is_nil(s.revoked_at)),
        set: [revoked_at: now()]
      )

    {:ok, count}
  end

  defp receipt(session, installation) do
    %{
      sessionId: session.id,
      partitionKey: session.partition_key,
      generation: session.generation,
      accessToken:
        Phoenix.Token.sign(Endpoint, @audience, {@audience, installation.public_id, session.id}),
      expiresIn: @access_ttl
    }
  end
end
