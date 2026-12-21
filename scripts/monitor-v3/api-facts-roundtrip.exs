# 仅在本任务隔离测试库回退并升级 API 事实字段，验证历史未知值与计量身份。
import Ecto.Query
alias GroupherServer.{Monitor, Repo}

managed = Application.fetch_env!(:groupher_server, :managed_database_target)
expected = "groupher_groupher_f9fb3a1b_f9fb3a1bf91ac25b_test"

unless managed[:hostname] == "127.0.0.1" and managed[:database] == expected do
  raise "仅允许 Monitor V3 已核验的隔离测试库"
end

config = Application.fetch_env!(:groupher_server, Repo)

Application.put_env(
  :groupher_server,
  Repo,
  config |> Keyword.put(:pool_size, 5) |> Keyword.put(:pool, DBConnection.ConnectionPool)
)

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Repo.start_link()
path = Path.expand("priv/repo/migrations", File.cwd!())
version = 20_261_218_000_300
[^version] = Ecto.Migrator.run(Repo, path, :down, to: version, log: false)
id = Ecto.UUID.generate()
request_id = "monitor-v3-legacy-" <> id
now = DateTime.utc_now(:second)

old = %{
  id: id,
  request_id: request_id,
  environment: Monitor.Findings.Window.environment(),
  credential_id: 9001,
  community_ids: [1001],
  status: 200,
  duration_ms: 342,
  occurred_at: now
}

Repo.insert_all(Monitor.API.Model.Request, [old])
[^version] = Ecto.Migrator.run(Repo, path, :up, to: version, log: false)
query = from(r in Monitor.API.Model.Request, where: r.request_id == ^request_id)
row = Repo.one!(query)
true = row.status == 200 and row.duration_ms == 342 and row.credential_id == 9001

true =
  Enum.all?(
    [
      :completed_at,
      :execution_status,
      :execution_error_count,
      :execution_error_classes,
      :operation_type,
      :root_field_count,
      :access_complete
    ],
    &(Map.fetch!(row, &1) == nil)
  )

[^version] = Ecto.Migrator.run(Repo, path, :down, to: version, log: false)
true = Repo.one!(select(query, [r], map(r, ^Map.keys(old)))) == old
[^version] = Ecto.Migrator.run(Repo, path, :up, to: version, log: false)
{1, _} = Repo.delete_all(query)

IO.puts(
  "API facts down/up/down/up passed; legacy completion/execution remain unknown; identity, meter and HTTP facts unchanged"
)
