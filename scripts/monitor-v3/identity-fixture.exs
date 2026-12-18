# 仅用于本 worktree 隔离开发库的身份迁移演练，不启动应用或任务调度。
import Ecto.Query
alias GroupherServer.{CMS, Passport, Repo}
alias Passport.Model.GlobalPassport
alias CMS.Model.Passport, as: CommunityPassport

managed = Application.fetch_env!(:groupher_server, :managed_database_target)

unless managed[:hostname] == "127.0.0.1" and String.ends_with?(managed[:database], "_dev") do
  raise "身份演练仅允许已核验的隔离开发库"
end

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Repo.start_link()
fixture = Path.expand("../../.playwright/monitor-v3/private/identity-fixture.term", File.cwd!())

case System.argv() do
  ["seed"] ->
    global = Repo.one!(from(p in GlobalPassport, order_by: p.id, limit: 1))
    existing_community = Repo.one(from(p in CommunityPassport, order_by: p.id, limit: 1))
    community_created? = is_nil(existing_community)

    community =
      existing_community || Repo.insert!(%CommunityPassport{user_id: global.user_id, rules: %{}})

    unless not Map.has_key?(global.permissions, "api.monitor.platform.read") do
      raise "演练目标已有目标权限，拒绝覆盖"
    end

    Repo.update!(
      Ecto.Changeset.change(global,
        permissions: Map.put(global.permissions, "api.observer.platform.read", true)
      )
    )

    Repo.update!(
      Ecto.Changeset.change(community,
        rules:
          Map.put(community.rules || %{}, "monitor-v3-rehearsal", %{"api.observer.read" => true})
      )
    )

    job =
      Repo.insert!(%Oban.Job{
        worker: "GroupherServer.Observer.Rehearsal",
        queue: "default",
        state: "cancelled",
        cancelled_at: DateTime.utc_now(),
        args: %{
          "module" => "GroupherServer.Observer.Rehearsal",
          "permission" => "api.observer.read",
          "environment" => "production-cn",
          "detector" => "mcp_parameter_error"
        }
      })

    File.write!(
      fixture,
      :erlang.term_to_binary(%{
        global: global,
        community: community,
        community_created?: community_created?,
        job: job.id
      })
    )

    File.chmod!(fixture, 0o600)
    IO.puts("隔离授权与已取消任务夹具已建立")

  [mode] when mode in ["verify-up", "verify-down", "restore"] ->
    saved = fixture |> File.read!() |> :erlang.binary_to_term([:safe])
    global = Repo.get!(GlobalPassport, saved.global.id)
    community = Repo.get!(CommunityPassport, saved.community.id)
    job = Repo.get!(Oban.Job, saved.job)

    if mode == "restore" do
      Repo.update!(
        Ecto.Changeset.change(global,
          permissions: saved.global.permissions,
          revision: saved.global.revision
        )
      )

      if saved.community_created? do
        Repo.delete!(community)
      else
        Repo.update!(Ecto.Changeset.change(community, rules: saved.community.rules))
      end

      Repo.delete!(job)
      IO.puts("仅本轮授权和任务夹具已恢复")
    else
      {domain, module, revision} =
        if mode == "verify-up", do: {"monitor", "Monitor", 1}, else: {"observer", "Observer", 2}

      expected_global = Map.put(saved.global.permissions, "api.#{domain}.platform.read", true)

      expected_community =
        Map.put(saved.community.rules || %{}, "monitor-v3-rehearsal", %{
          "api.#{domain}.read" => true
        })

      true = global.permissions == expected_global
      true = global.revision == saved.global.revision + revision
      true = community.rules == expected_community
      true = job.worker == "GroupherServer.#{module}.Rehearsal"

      true =
        job.args == %{
          "module" => "GroupherServer.#{module}.Rehearsal",
          "permission" => "api.#{domain}.read",
          "environment" => "production-cn",
          "detector" => "mcp_parameter_error"
        }

      true = job.state == "cancelled"
      IO.puts("授权、嵌套规则、revision、任务身份、环境和检测器标识核对通过：#{mode}")
    end

  _ ->
    raise "用法：mix run --no-start ../../scripts/monitor-v3/identity-fixture.exs seed|verify-up|verify-down|restore"
end
