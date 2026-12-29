defmodule GroupherServer.Passport do
  @moduledoc """
  Passport 持有通用授权合同、操作者绑定的 Scope 和全局权限事实。

      领域事实 -> Passport.Scope -> Passport.allowed? -> Gate
  """

  alias __MODULE__.{Catalog, GateAction, Permissions, Scope, SeedPrivileges, Store}
  alias __MODULE__.Model.GlobalPassport
  alias __MODULE__.Scope.GlobalGrant
  alias GroupherServer.Accounts
  alias Accounts.Model.User

  @doc "列出全部已注册 action。"
  defdelegate actions(), to: GateAction
  @doc "构造调用方事务使用的全局权限 changeset。"
  defdelegate global_changeset(row, attrs), to: GlobalPassport, as: :changeset

  @doc "列出指定范围的授权项和依赖。"
  defdelegate catalog(scope), to: Catalog, as: :list
  @doc "查找单项 action 的授权合同。"
  defdelegate action(action), to: Catalog, as: :get
  @doc "根据指定作用域验证权限表。"
  defdelegate validate_permissions(scope, permissions), to: Catalog
  @doc "取得 action 的权限依赖。"
  defdelegate requirements(action, thread \\ nil), to: Catalog
  @doc "读取已验证用户的全局 Scope。"
  defdelegate global_scope(actor), to: Store
  @doc "读取稳定账号对应的标准化全局权限。"
  defdelegate global_facts(user_id), to: Store
  @doc "规范联合查询返回的全局权限事实。"
  defdelegate global_row_facts(row), to: Store
  @doc "在事务内锁定并复核当前 root 权限。"
  defdelegate require_root_in_transaction(user_id), to: Store

  @doc "读取账号的全局 root 属性。"
  defdelegate system_root?(user_id), to: Store
  @doc "依据实体和当前 action 判定请求是否授权。"
  defdelegate delegable?(actor, scope, action), to: Permissions

  defdelegate allowed?(actor, scope, action), to: Permissions
  @doc "依据实体和实际 thread 判定请求是否授权。"
  defdelegate allowed?(actor, scope, action, thread), to: Permissions
  @doc "检查查询 action 是否处于可信凭据的授权上限以内。"
  defdelegate credential_allows?(actor, scope, action, thread), to: Permissions
  @doc "判断当前 article action 是否可由作者身份授权。"
  defdelegate owner_article_action?(action), to: Permissions

  @doc "将已验证的社区事实绑定到操作者和社区。"
  defdelegate community_scope(actor_id, community_id, global, membership), to: Scope
  @doc "将已验证的文章事实绑定到操作者和文章。"
  defdelegate article_scope(actor_id, article_id, owner_id, global, membership), to: Scope

  @doc "在调用方事务中按已加载的权限版本增加全局授权。"
  def grant_in_transaction(
        %User{id: id},
        %GlobalGrant{subject_id: id, current: current},
        additions
      )
      when is_integer(id) and is_map(additions) do
    Store.grant_global_in_transaction(id, current, additions)
  end

  def grant_in_transaction(_, _, _), do: {:error, :invalid_scope}

  @doc "在调用方事务中撤销全局授权和相关依赖。"
  def revoke_in_transaction(
        %User{id: id},
        %GlobalGrant{subject_id: id, current: current},
        removals
      )
      when is_integer(id) and is_list(removals) do
    Store.revoke_global_in_transaction(id, current, removals)
  end

  def revoke_in_transaction(_, _, _), do: {:error, :invalid_scope}

  @doc "按领域事务加载的版本增加指定账号的全局授权。"
  defdelegate grant_global_in_transaction(user_id, current, additions), to: Store
  @doc "按领域事务加载的版本撤销指定账号的全局授权。"
  defdelegate revoke_global_in_transaction(user_id, current, removals), to: Store
  @doc "在已开启的 Seed 事务内配置由运行记录拥有的全局权限。"
  defdelegate seed_global_provision!(users, expected, roles), to: SeedPrivileges, as: :provision!
  @doc "核对 Seed 运行记录与当前全局权限版本。"
  defdelegate seed_globals_valid?(users, expected), to: SeedPrivileges, as: :valid?
  @doc "按稳定顺序锁定 Seed 用户和全局权限行。"
  defdelegate seed_global_lock!(users), to: SeedPrivileges, as: :lock_owned!
  @doc "判断 Seed 的全局权限是否已完成清理。"
  defdelegate seed_globals_cleaned?(users), to: SeedPrivileges, as: :globals_cleaned?
  @doc "在校验权限版本后删除 Seed 运行拥有的权限行。"
  defdelegate seed_global_delete!(users, expected), to: SeedPrivileges, as: :delete_owned!
  @doc "在现有 Seed 事务中临时赋予 root，完成操作后恢复原权限。"
  defdelegate with_seed_root!(user_id, fun), to: SeedPrivileges, as: :with_temporary_root!
end
