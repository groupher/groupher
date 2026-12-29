defmodule Mix.Tasks.PublicContract.Cutover do
  @moduledoc """
  关闭流量与签发 -> 按批次生成清单 -> 核对数据库和影响范围 -> 事务内撤销、复查。
  须在完整仓库的 backend/api 下运行，读取同一提交内 V2 与 V2.1 的审查快照。
  只输出标识、动作和原因。使用已有凭据撤销路径记录管理审计。
  """
  use Mix.Task
  import Ecto.Query
  alias GroupherServer.{Accounts, Repo}
  alias Accounts.Model.Credential
  alias GroupherServer.CMS.Model.CommunityAdmin

  @shortdoc "生成或执行 Public Contract V2.1 切换清单"
  @old "mcp.content.read"
  @reviewed Path.expand(
              "../../../../../docs/migrations/evidence/public-contract-v2.1-reviewed.json",
              __DIR__
            )

  @impl true
  def run([batch | options]) when batch in ["B5", "B6"] do
    Mix.Task.run("app.config")

    {:ok, report, _} =
      Ecto.Migrator.with_repo(Repo, fn _ ->
        case options do
          [] ->
            inventory(batch)

          ["--apply", file] ->
            case apply_review(batch, File.read!(file)) do
              {:ok, result} -> result
              {:error, reason} -> Mix.raise("切换已回滚：#{inspect(reason)}")
            end

          _ ->
            Mix.raise("用法：mix public_contract.cutover B5|B6 [--apply 清单文件]")
        end
      end)

    Mix.shell().info(Jason.encode!(report))
  end

  def run(_), do: Mix.raise("必须指定 B5 或 B6")

  @doc "按凭据及全部社区授权生成只读清单，包括尚未恢复的用户权限。"
  def inventory(batch) when batch in ["B5", "B6"] do
    operations = @reviewed |> File.read!() |> Jason.decode!() |> Map.values()
    writes = for %{"effect" => "write", "action" => action} <- operations, do: action
    introduced = for %{"effect" => "read", "action" => action} <- operations, do: action

    before =
      @reviewed
      |> String.replace("v2.1-reviewed", "v2-reviewed")
      |> File.read!()
      |> Jason.decode!()

    added = introduced -- Enum.map(Map.values(before), & &1["action"])

    credentials =
      from(c in Credential, where: is_nil(c.revoked_at), order_by: c.id, preload: :grants)
      |> Repo.all(log: false)
      |> Enum.flat_map(fn credential ->
        grants =
          for grant <- Enum.sort_by(credential.grants, & &1.community_id) do
            %{community: grant.community_id, actions: Enum.sort(Map.keys(grant.permissions))}
          end

        actions = Enum.flat_map(grants, & &1.actions)

        reason =
          cond do
            batch == "B5" and credential.mode == :api ->
              "新增本人查询及正式读取"

            batch == "B5" and @old in actions ->
              "旧内容动作拆分"

            batch == "B5" and Enum.any?(actions, &(&1 in added)) ->
              "存量授权可激活新增动作"

            batch == "B6" and credential.mode == :api and Enum.any?(actions, &(&1 in writes)) ->
              "新增命令副作用"

            true ->
              nil
          end

        if reason do
          [
            %{
              id: credential.id,
              mode: credential.mode,
              type: credential.type,
              grants: grants,
              reason: reason
            }
          ]
        else
          []
        end
      end)

    admins =
      if batch == "B5" do
        from(a in CommunityAdmin,
          order_by: a.id,
          select: %{id: a.id, community: a.community_id, permissions: a.permissions}
        )
        |> Repo.all(log: false)
        |> Enum.filter(&Map.has_key?(&1.permissions, @old))
      else
        []
      end

    %{
      batch: batch,
      database: Repo.config()[:database],
      credentials: credentials,
      admins: admins,
      counts: %{credentials: length(credentials), admins: length(admins)}
    }
  end

  @doc "仅执行与当前数据库清单完全相符的已审查计划。"
  def apply_review(batch, reviewed) do
    Repo.transaction(fn ->
      plan = inventory(batch)

      if Jason.decode!(reviewed) != Jason.decode!(Jason.encode!(plan)),
        do: Repo.rollback(:changed_inventory)

      for entry <- plan.credentials do
        credential = Repo.get!(Credential, entry.id, log: false)

        case Accounts.revoke_credential(credential, credential.user_id, Ecto.UUID.generate()) do
          {:ok, %{revoked_at: time}} when not is_nil(time) -> time
          _ -> Repo.rollback(:revocation_failed)
        end
      end

      for entry <- plan.admins do
        admin = Repo.one!(from(a in CommunityAdmin, where: a.id == ^entry.id, lock: "FOR UPDATE"))
        if admin.permissions != entry.permissions, do: Repo.rollback(:changed_inventory)

        admin
        |> Ecto.Changeset.change(
          permissions: Map.delete(admin.permissions, @old),
          revision: admin.revision + 1
        )
        |> Repo.update!()
      end

      if inventory(batch).counts != %{credentials: 0, admins: 0}, do: Repo.rollback(:incomplete)
      plan.counts
    end)
  end
end
