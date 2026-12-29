defmodule GroupherServer.Passport.Store do
  @moduledoc """
  读写 Passport 的全局权限和版本。调用方事务负责锁定目标用户。

      调用方事务 -> Passport.Store -> passport.global_passports
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Passport, Repo}
  alias Accounts.Model.User
  alias Passport.Catalog
  alias Passport.Model.GlobalPassport
  alias Passport.Scope.Global

  @doc "Loads Global facts for an already authenticated actor."
  def global_scope(%User{id: user_id}) when is_integer(user_id) do
    case global_facts(user_id) do
      {:ok, global} -> {:ok, %Global{actor_id: user_id, global: global}}
      {:error, _reason} = error -> error
    end
  end

  def global_scope(_), do: {:error, :invalid_scope}

  @doc "Reads the current Global Passport facts for a stable user identity."
  def global_facts(user_id) when is_integer(user_id) do
    GlobalPassport |> Repo.get_by(user_id: user_id) |> global_row_facts()
  end

  def global_facts(_), do: {:error, :invalid_user}

  def global_row_facts(nil), do: {:ok, %{is_root: false, permissions: %{}}}

  def global_row_facts(%GlobalPassport{} = row) do
    with {:ok, permissions} <- Catalog.validate_permissions(:global, row.permissions) do
      {:ok, %{is_root: row.is_root, permissions: permissions}}
    end
  end

  @doc "在调用方事务内锁定当前全局权限并复核 root。"
  def require_root_in_transaction(user_id) when is_integer(user_id) do
    with true <- Repo.in_transaction?(),
         row <-
           Repo.one(from(p in GlobalPassport, where: p.user_id == ^user_id, lock: "FOR UPDATE")),
         {:ok, %{is_root: true}} <- global_row_facts(row) do
      {:ok, :authorized}
    else
      _ -> {:error, :unauthorized}
    end
  end

  @doc "Reads the current system-root fact for a stable user identity."
  def system_root?(user_id) do
    case global_facts(user_id) do
      {:ok, %{is_root: is_root}} -> {:ok, is_root}
      {:error, _reason} = error -> error
    end
  end

  @doc "Grants Global permissions, preserving other grants and the root flag."
  def grant_global_in_transaction(user_id, current, additions)
      when is_integer(user_id) and is_map(additions) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, raw_existing} <- existing_permissions(user_id, current),
         {:ok, existing} <- Catalog.validate_permissions(:global, raw_existing),
         combined <-
           Map.merge(existing, additions, fn _key, old, value ->
             if value == false, do: old, else: value
           end),
         {:ok, normalized} <- Catalog.validate_permissions(:global, combined) do
      CMS.change_co_author_review_permission(user_id, :global, existing, normalized, fn ->
        persist_global(user_id, current, normalized)
      end)
    end
  end

  @doc "Revokes Global permissions and any grants that depend on them."
  def revoke_global_in_transaction(user_id, current, removals)
      when is_integer(user_id) and is_list(removals) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, raw_existing} <- existing_permissions(user_id, current),
         {:ok, existing} <- Catalog.validate_permissions(:global, raw_existing),
         {:ok, :pass} <- validate_removals(removals, :global),
         remaining <- cascade_removals(existing, removals),
         {:ok, normalized} <- Catalog.validate_permissions(:global, remaining) do
      CMS.change_co_author_review_permission(user_id, :global, existing, normalized, fn ->
        persist_global(user_id, current, normalized)
      end)
    end
  end

  defp require_transaction do
    if Repo.in_transaction?(), do: {:ok, :pass}, else: {:error, :transaction_required}
  end

  defp existing_permissions(_user_id, nil), do: {:ok, %{}}

  defp existing_permissions(user_id, %GlobalPassport{user_id: user_id, permissions: permissions})
       when is_map(permissions) do
    {:ok, permissions}
  end

  defp existing_permissions(_user_id, _current), do: {:error, :permission_scope_mismatch}

  defp validate_removals(removals, scope) do
    Enum.reduce_while(removals, {:ok, :pass}, fn action, _acc ->
      case Catalog.get(action) do
        {:ok, %{scope: ^scope, grantable: true}} -> {:cont, {:ok, :pass}}
        {:ok, %{scope: ^scope}} -> {:halt, {:error, :permission_not_grantable}}
        {:ok, _} -> {:halt, {:error, :permission_scope_mismatch}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp cascade_removals(existing, removals) do
    remaining = Map.drop(existing, removals)

    dependent =
      Enum.filter(remaining, fn {action, true} ->
        {:ok, metadata} = Catalog.get(action)
        Enum.any?(metadata.requires, &(not Map.has_key?(remaining, &1)))
      end)
      |> Enum.map(&elem(&1, 0))

    if dependent == [], do: remaining, else: cascade_removals(remaining, dependent)
  end

  defp persist_global(user_id, nil, permissions) when map_size(permissions) == 0 do
    if Repo.exists?(from(passport in GlobalPassport, where: passport.user_id == ^user_id)) do
      {:error, :permission_revision_conflict}
    else
      {:ok, nil}
    end
  end

  defp persist_global(user_id, nil, permissions) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    id = Ecto.UUID.generate()

    case Repo.insert_all(
           GlobalPassport,
           [
             %{
               id: id,
               user_id: user_id,
               permissions: permissions,
               is_root: false,
               revision: 1,
               inserted_at: now,
               updated_at: now
             }
           ],
           on_conflict: :nothing,
           conflict_target: [:user_id]
         ) do
      {1, _} -> {:ok, Repo.get!(GlobalPassport, id)}
      {0, _} -> {:error, :permission_revision_conflict}
    end
  end

  defp persist_global(user_id, %GlobalPassport{id: id, revision: revision}, permissions) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {count, _} =
      GlobalPassport
      |> where(
        [passport],
        passport.id == ^id and passport.user_id == ^user_id and passport.revision == ^revision
      )
      |> Repo.update_all(set: [permissions: permissions, updated_at: now], inc: [revision: 1])

    case count do
      1 -> {:ok, Repo.get!(GlobalPassport, id)}
      0 -> {:error, :permission_revision_conflict}
    end
  end
end
