unless Mix.env() == :test, do: raise("catalog capture requires MIX_ENV=test")
cfg = GroupherServer.Repo.config()

unless cfg[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test",
  do: raise("only the owned A0 isolated test database is allowed")

report_path = System.fetch_env!("A0_CATALOG_REPORT")
if File.exists?(report_path), do: raise("refusing to overwrite existing catalog evidence")
{:ok, _} = Application.ensure_all_started(:postgrex)

options =
  Keyword.take(cfg, [
    :hostname,
    :port,
    :username,
    :password,
    :database,
    :socket_dir,
    :ssl,
    :parameters
  ])

{:ok, connection} = Postgrex.start_link(options)

read = fn sql, params ->
  result = Postgrex.query!(connection, sql, params, timeout: 5000)
  Enum.map(result.rows, &Map.new(Enum.zip(result.columns, &1)))
end

try do
  Postgrex.query!(connection, "BEGIN READ ONLY", [])

  foreign_keys =
    read.(
      """
      SELECT ns.nspname AS schema_name, c.relname AS source_table, con.conname,
             nt.nspname AS referenced_schema, t.relname AS referenced_table,
             con.confdeltype::text AS delete_action, pg_get_constraintdef(con.oid) AS definition
      FROM pg_constraint con JOIN pg_class c ON c.oid=con.conrelid
      JOIN pg_namespace ns ON ns.oid=c.relnamespace
      JOIN pg_class t ON t.oid=con.confrelid JOIN pg_namespace nt ON nt.oid=t.relnamespace
      WHERE con.contype='f' AND (ns.nspname IN ('cms','accounts') OR nt.nspname IN ('cms','accounts'))
      ORDER BY ns.nspname,c.relname,con.conname
      """,
      []
    )

  triggers =
    read.(
      """
      SELECT n.nspname AS schema, c.relname AS "table", t.tgname AS name,
             t.tgenabled::text AS enabled, pg_get_triggerdef(t.oid) AS definition,
             pn.nspname AS function_schema, p.proname AS function_name,
             pg_get_functiondef(p.oid) AS function_definition
      FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
      JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_proc p ON p.oid=t.tgfoid
      JOIN pg_namespace pn ON pn.oid=p.pronamespace
      WHERE NOT t.tgisinternal AND n.nspname NOT LIKE 'pg_%' AND n.nspname <> 'information_schema'
      ORDER BY n.nspname,c.relname,t.tgname
      """,
      []
    )

  tables =
    Path.join(Path.dirname(report_path), "physical-model-types.json")
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!("rows")
    |> Enum.map(& &1["table"])
    |> Enum.uniq()

  columns =
    read.(
      """
      SELECT n.nspname AS schema_name, c.relname AS table_name, a.attname AS column_name,
             format_type(a.atttypid,a.atttypmod) AS database_type
      FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      JOIN pg_attribute a ON a.attrelid=c.oid
      WHERE n.nspname IN ('cms','accounts') AND c.relname=ANY($1::text[])
        AND a.attname IN ('id','user_id','article_id','comment_id','community_id','binding_id')
        AND a.attnum>0 AND NOT a.attisdropped
      ORDER BY n.nspname,c.relname,a.attnum
      """,
      [tables]
    )

  Postgrex.query!(connection, "ROLLBACK", [])

  File.write!(
    report_path,
    Jason.encode!(
      %{
        database: cfg[:database],
        captured_at: DateTime.utc_now(),
        scope:
          "read-only whole relevant FK catalog, all non-internal application triggers, actual model ID column types; includes isolated experiment schemas where present",
        foreign_keys: foreign_keys,
        triggers: triggers,
        columns: columns
      },
      pretty: true
    ) <> "\n"
  )

  IO.inspect(%{
    foreign_keys: length(foreign_keys),
    triggers: length(triggers),
    columns: length(columns)
  })
after
  GenServer.stop(connection)
end
