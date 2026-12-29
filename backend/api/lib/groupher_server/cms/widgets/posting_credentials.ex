defmodule GroupherServer.CMS.Widgets.PostingCredentials do
  @moduledoc """
  Binds a Widget write to its live installation and anonymous or registered author.

  Widget 写请求 -> PostingCredentials -> 安装、社区与作者
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.{BrowserSession, User}
  alias CMS.Model.CommunityWidget
  alias GroupherServerWeb.Endpoint
  alias Helper.Guardian.BrowserAccess

  @audience "widget-account-submission"
  @ttl 300

  def account(installation, origin, cookie, issue?) when is_binary(cookie) do
    with {:ok, %{user: user, ref: ref, expires_at: exp}} <- browser_reader(cookie),
         id = user.id,
         ttl when ttl > 0 <- min(@ttl, exp - System.system_time(:second)) do
      account = %{login: user.login}

      if issue? do
        proof =
          Phoenix.Token.encrypt(
            Endpoint,
            @audience,
            {installation.public_id, installation.community_id, origin, ref, id, exp}
          )

        {:ok, Map.merge(account, %{accessToken: "account." <> proof, expiresIn: ttl})}
      else
        {:ok, account}
      end
    else
      _ -> {:error, :invalid_credential}
    end
  end

  def browser_reader(cookie) when is_binary(cookie) do
    with {:ok, %{"sid" => ref, "sub" => subject, "exp" => exp}} <-
           BrowserAccess.decode_claims(cookie),
         {id, ""} <- Integer.parse(subject),
         %User{} = user <- registered_author(ref, id, false),
         true <- exp > System.system_time(:second) do
      {:ok, %{user: user, ref: ref, expires_at: exp}}
    else
      _ -> {:error, :invalid_credential}
    end
  end

  @doc "Holds the admitted installation and author session until the business command commits."
  def with_submission(public_id, origin, token, command) when is_function(command, 1) do
    Repo.transaction(fn ->
      with {:ok, installation} <- CMS.Widgets.Query.resolve(public_id, origin),
           true <-
             Repo.exists?(
               from(w in CommunityWidget,
                 where:
                   w.id == ^installation.id and w.public_id == ^public_id and w.enabled and
                     w.community_id == ^installation.community_id and ^origin in w.allowed_origins,
                 lock: "FOR SHARE"
               )
             ),
           {:ok, evidence} <- verify(installation, origin, token),
           {:ok, result} <- command.(evidence) do
        result
      else
        false -> Repo.rollback(:widget_unavailable)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp verify(installation, origin, "account." <> proof) do
    with {:ok, {public_id, community_id, ^origin, ref, id, exp}} <-
           Phoenix.Token.decrypt(Endpoint, @audience, proof, max_age: @ttl),
         true <-
           public_id == installation.public_id and community_id == installation.community_id and
             exp > System.system_time(:second),
         %User{} = user <- registered_author(ref, id, true) do
      {:ok, %{author: user, installation: installation}}
    else
      _ -> {:error, :invalid_credential}
    end
  end

  defp verify(installation, _origin, token) do
    Accounts.verify_anonymous_submission(installation, token, true)
  end

  defp registered_author(ref, id, lock?) do
    now = DateTime.utc_now()

    query =
      from(s in BrowserSession,
        join: u in User,
        on: s.user_id == u.id,
        where:
          s.ref == ^ref and s.user_id == ^id and s.status == :active and
            s.absolute_expires_at > ^now and u.type == :registered,
        select: u
      )

    if lock?, do: Repo.one(lock(query, "FOR SHARE")), else: Repo.one(query)
  end
end
