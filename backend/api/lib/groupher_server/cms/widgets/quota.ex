defmodule GroupherServer.CMS.Widgets.Quota do
  @moduledoc """
  Counts Widget requests per installation and IP in shared one-minute windows.
  PostgreSQL's clock and atomic UPSERT give all Phoenix replicas one quota.

      Endpoint -> CMS quota -> shared PostgreSQL window
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.WidgetRequestBucket

  defmacrop database_minute do
    quote do
      fragment("floor(extract(epoch from statement_timestamp()) / 60)::bigint")
    end
  end

  def consume(type, key) do
    limit =
      Application.get_env(:groupher_server, :widget_quota, ip: 240, installation: 1200)[type]

    subject = Atom.to_string(type) <> ":" <> Base.encode16(:crypto.hash(:sha256, key))

    initial =
      from(row in values([%{subject: subject}], %{subject: :string}),
        select: %{subject: row.subject, minute: database_minute(), requests: 1}
      )

    on_conflict =
      from(bucket in WidgetRequestBucket,
        where:
          bucket.minute < fragment("EXCLUDED.minute") or
            (bucket.minute == fragment("EXCLUDED.minute") and bucket.requests < ^limit),
        update: [
          set: [
            minute: fragment("EXCLUDED.minute"),
            requests:
              fragment(
                "CASE WHEN ? = EXCLUDED.minute THEN ? + 1 ELSE 1 END",
                bucket.minute,
                bucket.requests
              )
          ]
        ]
      )

    case Repo.insert_all(WidgetRequestBucket, initial,
           conflict_target: [:subject],
           on_conflict: on_conflict
         ) do
      {1, _} -> {:ok, :pass}
      {0, _} -> {:error, :rate_limited}
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :quota_unavailable}
  end

  def cleanup do
    expired = from(bucket in WidgetRequestBucket, where: bucket.minute < database_minute() - 2)
    {deleted, _} = Repo.delete_all(expired)
    {:ok, deleted}
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :quota_unavailable}
  end
end
