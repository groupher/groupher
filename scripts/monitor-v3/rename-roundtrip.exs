# 单进程演练原地 schema 改名，核对对象 OID、记录身份及回退。
import Ecto.Query
alias GroupherServer.Repo

managed = Application.fetch_env!(:groupher_server, :managed_database_target)

unless managed[:hostname] == "127.0.0.1" and String.ends_with?(managed[:database], "_dev") do
  raise "仅允许已核验的隔离开发库"
end

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Repo.start_link()

signature = fn prefix ->
  objects =
    Repo.all(
      from(object in "pg_class",
        prefix: "pg_catalog",
        join: ns in "pg_namespace",
        on: object.relnamespace == ns.oid,
        where: ns.nspname == ^prefix,
        order_by: object.relname,
        select: {object.relname, object.oid}
      )
    )

  namespace =
    Repo.one!(
      from(ns in "pg_namespace",
        prefix: "pg_catalog",
        where: ns.nspname == ^prefix,
        select: ns.oid
      )
    )

  ids =
    for {table, keys} <- [
          {"log_events", [:event_id]},
          {"log_read_audits", [:event_id]},
          {"ticket_projection_inputs", [:id]},
          {"mcp_calls", [:call_id]},
          {"mcp_feedbacks", [:call_id, :category]},
          {"mcp_product_links", [:id]},
          {"mcp_feedback_quotas", [:environment, :subject]},
          {"api_requests", [:id]},
          {"credential_access_events", [:id]},
          {"findings", [:finding_id]},
          {"detector_states", [:id]},
          {"finding_dispositions", [:finding_id, :status_version]}
        ],
        into: %{} do
      ordering = Enum.map(keys, &{:asc, &1})

      {table,
       Repo.all(from(row in table, prefix: ^prefix, order_by: ^ordering, select: map(row, ^keys)))}
    end

  %{objects: objects, namespace: namespace, ids: ids}
end

before = signature.("observer")
path = Path.expand("priv/repo/migrations", File.cwd!())
version = 20_261_218_000_200
[^version] = Ecto.Migrator.run(Repo, path, :up, to: version, log: false)
true = before == signature.("monitor")
[^version] = Ecto.Migrator.run(Repo, path, :down, to: version, log: false)
true = before == signature.("observer")
IO.puts("schema OID、#{length(before.objects)} 个对象 OID 和 12 类稳定记录身份在升级及回退后完全一致")
