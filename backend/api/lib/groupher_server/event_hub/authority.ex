defmodule GroupherServer.EventHub.Authority do
  @moduledoc """
  恢复、查询和保留策略的受控装配。未装配时拒绝管理操作。

      受控配置 -> 权限复核 -> 领域证据
  """

  alias GroupherServer.{Accounts, Passport}
  alias Helper.Guardian.BrowserAccess

  @doc false
  def owner do
    module = Application.get_env(:groupher_server, :event_hub_authority)

    callbacks = [
      recovery_scope: 0,
      authorize: 4,
      admit: 3,
      recoverable: 2,
      retention: 1,
      dependency: 3
    ]

    if is_atom(module) and not is_nil(module) and Code.ensure_loaded?(module) and
         Enum.all?(callbacks, fn {name, arity} -> function_exported?(module, name, arity) end) do
      {:ok, module}
    else
      {:error, :unauthorized}
    end
  end

  @doc false
  def authorize(owner, action, %{user_id: id, session_ref: ref, token: token}, input, row)
      when is_integer(id) and id > 0 and is_binary(ref) and is_binary(token) do
    identity = %{user_id: id, session_ref: ref}
    audit = %{actor_type: :platform, actor_ref: "user/#{id}"}

    with {:ok, ^owner} <- owner(),
         {:ok, %{"sid" => ^ref, "sub" => subject}} <- BrowserAccess.decode_claims(token),
         true <- subject == to_string(id),
         {:ok, :authorized} <- permission(identity, action, row),
         true <- granted?(owner, action, id),
         request = Map.merge(input, audit),
         {:ok, :authorized} <- owner.authorize(action, request, row, identity) do
      {:ok, request}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def authorize(_, _, _, _, _), do: {:error, :unauthorized}

  defp permission(%{user_id: id, session_ref: ref}, action, row)
       when action in [:retry, :clean] and not is_nil(row) do
    with {:ok, _} <- Accounts.require_recent_browser_session(ref, id),
         {:ok, :authorized} <- Passport.require_root_in_transaction(id) do
      {:ok, :authorized}
    end
  end

  defp permission(%{user_id: id, session_ref: ref}, _, _) do
    with true <- Accounts.profiles_browser_sessions_active_for_user?(id, ref),
         {:ok, true} <- Passport.system_root?(id) do
      {:ok, :authorized}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp granted?(owner, action, id) do
    {config, scope} =
      case action do
        :retry -> {:event_hub_recovery_grants, owner.recovery_scope()}
        _ -> {:event_hub_management_grants, action}
      end

    case Application.get_env(:groupher_server, config) do
      %{^scope => ids} when is_atom(scope) and not is_nil(scope) and is_list(ids) ->
        Enum.all?(ids, &(is_integer(&1) and &1 > 0)) and id in ids

      _ ->
        false
    end
  end
end
