defmodule GroupherServer.Observer.Gate do
  @moduledoc """
  将操作者绑定的 Passport 权限事实应用到 Observer 的查询与处置目标。

      Actor + Passport Scope -> 当前范围与来源 -> 查询或锁定目标
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, Auth, Observer, Passport}
  alias Accounts.Model.User
  alias Auth.Actor
  alias Observer.Findings.{Model.Finding, Window}
  alias Passport.GateAction, as: Action

  @doc "将通过授权的范围及来源应用到发现查询。"
  def scope(query, range, source, {actor, facts}) do
    with {:ok, :pass} <- read_access(actor, range, source, facts),
         {:ok, identity} <- Window.identity(range) do
      {:ok,
       where(
         query,
         [f],
         f.environment == ^identity.environment and f.scope_key == ^identity.scope_key and
           f.source == ^source
       )}
    end
  end

  @doc "校验选定来源的读取权限及同一范围的 Passport 事实。"
  def read_access(actor, :global, "mcp", %Passport.Scope.Global{} = facts) do
    allowed(actor, facts, Action.mcp_insights_read())
  end

  def read_access(
        actor,
        {:community, id},
        "logs",
        %Passport.Scope.Community{
          community_id: id
        } = facts
      ) do
    allowed(actor, facts, Action.logger_read())
  end

  def read_access(actor, :global, "logs", %Passport.Scope.Global{} = scope) do
    allowed(actor, scope, Action.logger_platform_read())
  end

  def read_access(
        actor,
        {:community, id},
        "mcp",
        %Passport.Scope.Community{community_id: id} = scope
      ) do
    allowed(actor, scope, Action.mcp_community_read())
  end

  def read_access(actor, :global, "api", %Passport.Scope.Global{} = scope) do
    allowed(actor, scope, Action.api_observer_platform_read())
  end

  def read_access(
        actor,
        {:community, id},
        "api",
        %Passport.Scope.Community{community_id: id} = scope
      ) do
    allowed(actor, scope, Action.api_observer_read())
  end

  def read_access(_, _, _, _), do: {:error, :permission_denied}

  @doc "按 login 查询日志时额外校验当前范围的用户检索权限。"
  def logs_user_access(_actor, _range, _facts, nil), do: {:ok, :pass}

  def logs_user_access(actor, :global, facts, _login) do
    allowed(actor, facts, Action.logger_platform_user_read())
  end

  def logs_user_access(actor, {:community, _}, facts, _login) do
    allowed(actor, facts, Action.logger_user_read())
  end

  @doc "给非字段入口加载并验证一次平台 MCP 读取权限。"
  def mcp_read_facts(actor), do: global_facts(actor, Action.mcp_insights_read())

  @doc "给处置事务加载并验证一次平台 MCP 管理权限。"
  def management_facts(actor), do: global_facts(actor, Action.mcp_insights_manage())

  @doc "校验事务所锁定的真实目标仍归当前授权范围和来源。"
  def access_check(actor, %Finding{source: "mcp", scope_key: "global"} = finding, facts) do
    with {:ok, %{environment: environment}} <- Window.identity(:global),
         true <- finding.environment == environment do
      allowed(actor, facts, Action.mcp_insights_manage())
    else
      _ -> {:error, :permission_denied}
    end
  end

  def access_check(_, _, _), do: {:error, :permission_denied}

  defp global_facts(%Actor{user: %User{} = user, credential: nil} = actor, action) do
    with {:ok, facts} <- Passport.global_scope(user),
         {:ok, :pass} <- allowed(actor, facts, action) do
      {:ok, facts}
    else
      _ -> {:error, :permission_denied}
    end
  end

  defp global_facts(_, _), do: {:error, :permission_denied}

  defp allowed(actor, facts, action) do
    case Passport.allowed?(actor, facts, action) do
      {:ok, true} -> {:ok, :pass}
      _ -> {:error, :permission_denied}
    end
  end
end
