defmodule GroupherServer.CMS.Outbox.DirectedAuthority do
  @moduledoc """
  定向工作的管理身份只在调用方事务中核验。

      浏览器凭据 -> 当前会话与 root -> 领域动作清单 -> 锁内复核
  """

  alias GroupherServer.{Accounts, Passport, Repo}
  alias Helper.Guardian.BrowserAccess

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc "按原领域、管理动作及当前权限核验操作者，不接受调用方提供的审计身份。"
  def authorize(owner, action, %{user_id: id, session_ref: ref, token: token})
      when owner in [:asset, :review, :press, :public_cache] and
             action in [:inspect, :retry, :hold] and is_integer(id) and id > 0 and
             is_binary(ref) and is_binary(token) do
    with true <- @test_build and Repo.in_transaction?(),
         {:ok, %{"sid" => ^ref, "sub" => subject}} <- BrowserAccess.decode_claims(token),
         true <- subject == to_string(id),
         {:ok, _} <- Accounts.require_recent_browser_session(ref, id),
         {:ok, :authorized} <- Passport.require_root_in_transaction(id),
         true <- granted?(owner, action, id) do
      {:ok, id}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def authorize(_, _, _), do: {:error, :unauthorized}

  defp granted?(owner, action, id) do
    key = {owner, action}

    case Application.get_env(:groupher_server, :directed_management_grants) do
      %{^key => ids} when is_list(ids) ->
        Enum.all?(ids, &(is_integer(&1) and &1 > 0)) and id in ids

      _ ->
        false
    end
  end
end
