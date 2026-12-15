defmodule GroupherServer.Passport.SeedPrivileges do
  @moduledoc """
  在调用方事务中管理 Seed 拥有的全局权限和临时 root。

      Seed 事务 -> 锁定账号和权限版本 -> Passport -> 恢复原权限
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, Passport, Repo}
  alias Accounts.Model.User
  alias Passport.Model.GlobalPassport

  def provision!(users, expected, roles) do
    unless Repo.in_transaction?(), do: raise("seed privilege transaction required")
    lock_users!(Map.values(users))
    ensure_owned!(users, expected)

    Map.new(roles, fn {name, permissions} ->
      user_id = Map.fetch!(users, name)

      row =
        case Repo.get_by(GlobalPassport, user_id: user_id) do
          nil ->
            %GlobalPassport{}
            |> GlobalPassport.changeset(%{user_id: user_id, permissions: permissions})
            |> Repo.insert!()

          row ->
            unless row.permissions == permissions and not row.is_root do
              Repo.rollback(:seed_unexpected_permissions)
            end

            row
        end

      {name, snapshot(row)}
    end)
  end

  def ensure_owned!(users, expected) do
    unless valid?(users, expected), do: Repo.rollback(:seed_unexpected_permissions)
    {:ok, :pass}
  end

  def valid?(users, expected) when is_map(users) and is_map(expected) do
    Enum.all?(users, fn {name, user_id} ->
      current = Repo.get_by(GlobalPassport, user_id: user_id)

      case {current, Map.get(expected, name)} do
        {nil, nil} -> true
        {%GlobalPassport{} = row, recorded} when is_map(recorded) -> snapshot(row) == recorded
        _ -> false
      end
    end) and Enum.all?(Map.keys(expected), &Map.has_key?(users, &1))
  end

  def valid?(_, _), do: false

  def lock_owned!(users) do
    unless Repo.in_transaction?(), do: raise("seed privilege transaction required")

    lock_users!(Map.values(users))

    Repo.all(
      from(p in GlobalPassport,
        where: p.user_id in ^Map.values(users),
        order_by: p.user_id,
        lock: "FOR UPDATE"
      )
    )

    {:ok, :pass}
  end

  def globals_cleaned?(users) do
    not Repo.exists?(from(p in GlobalPassport, where: p.user_id in ^Map.values(users)))
  end

  def delete_owned!(users, expected) do
    ensure_owned!(users, expected)
    ids = expected |> Map.values() |> Enum.map(&Map.fetch!(&1, "id"))
    {count, _} = Repo.delete_all(from(p in GlobalPassport, where: p.id in ^ids))
    if count != length(ids), do: Repo.rollback(:seed_permissions_changed)
    {:ok, :pass}
  end

  def with_temporary_root!(user_id, fun) when is_integer(user_id) and is_function(fun, 0) do
    unless Repo.in_transaction?(), do: raise("seed privilege transaction required")

    try do
      temporary_root!(user_id, fun)
    rescue
      error -> Repo.rollback({:seed_temporary_root_failed, error})
    end
  end

  defp temporary_root!(user_id, fun) do
    lock_users!([user_id])
    row = Repo.one(from(p in GlobalPassport, where: p.user_id == ^user_id, lock: "FOR UPDATE"))

    {temporary, original} =
      case row do
        nil ->
          created =
            %GlobalPassport{}
            |> GlobalPassport.changeset(%{user_id: user_id, is_root: true})
            |> Repo.insert!()

          {created, nil}

        %GlobalPassport{} = existing ->
          {count, _} =
            Repo.update_all(
              from(p in GlobalPassport,
                where: p.id == ^existing.id and p.revision == ^existing.revision
              ),
              set: [is_root: true]
            )

          if count != 1, do: Repo.rollback(:seed_permissions_changed)
          {%{existing | is_root: true}, existing}
      end

    case fun.() do
      {:error, reason} ->
        Repo.rollback(reason)

      result ->
        restore!(temporary, original)
        result
    end
  end

  defp restore!(temporary, original) do
    query =
      from(p in GlobalPassport,
        where:
          p.id == ^temporary.id and p.user_id == ^temporary.user_id and
            p.revision == ^temporary.revision and p.is_root == true and
            p.permissions == ^temporary.permissions
      )

    {count, _} =
      if original do
        Repo.update_all(query, set: [is_root: original.is_root])
      else
        Repo.delete_all(query)
      end

    if count != 1, do: Repo.rollback(:seed_permissions_changed)
  end

  defp lock_users!(ids) do
    ids = Enum.sort(ids)

    locked =
      Repo.all(
        from(u in User, where: u.id in ^ids, order_by: u.id, lock: "FOR UPDATE", select: u.id)
      )

    if locked != ids, do: Repo.rollback(:seed_user_missing)
  end

  defp snapshot(row) do
    %{
      "id" => row.id,
      "userId" => row.user_id,
      "revision" => row.revision,
      "isRoot" => row.is_root,
      "permissions" => row.permissions
    }
  end
end
