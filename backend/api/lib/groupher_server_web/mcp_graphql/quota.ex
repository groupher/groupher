defmodule GroupherServerWeb.McpGraphql.Quota do
  @moduledoc """
  使用 PostgreSQL 时钟和单条原子写入，在 Phoenix 副本之间共享 MCP 固定窗口额度。

      Policy.admit/2 -> Quota.charge/2 -> PostgreSQL UPSERT -> 准入结果

  """

  use Ecto.Schema
  import Ecto.Query

  alias GroupherServer.Repo
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.accounts()
  @primary_key false

  @window 60

  schema "mcp_quota_buckets" do
    field(:bucket_type, :string, primary_key: true)
    field(:bucket_id, :integer, primary_key: true)
    field(:observed_second, :integer)
    field(:used, :integer)
  end

  @doc "记录一次准入请求，并返回是否通过及超额等待时间。"
  def charge({kind, id}, limit, repo \\ Repo) do
    insert =
      from(
        clock in fragment(
          "(SELECT floor(extract(epoch from statement_timestamp()))::bigint AS second)"
        ),
        select: %{
          bucket_type: type(^Atom.to_string(kind), :string),
          bucket_id: type(^id, :integer),
          observed_second: type(clock.second, :integer),
          used: 1
        }
      )

    update =
      from(bucket in __MODULE__,
        where:
          fragment(
            "EXCLUDED.observed_second / ? >= ? / ?",
            @window,
            bucket.observed_second,
            @window
          ),
        update: [
          set: [
            observed_second:
              fragment("greatest(?, EXCLUDED.observed_second)", bucket.observed_second),
            used:
              fragment(
                "CASE WHEN EXCLUDED.observed_second / ? > ? / ? THEN 1 ELSE least(? + 1, ?) END",
                @window,
                bucket.observed_second,
                @window,
                bucket.used,
                ^(limit + 1)
              )
          ]
        ]
      )

    case repo.insert_all(__MODULE__, insert,
           on_conflict: update,
           conflict_target: [:bucket_type, :bucket_id],
           returning: [:used, :observed_second]
         ) do
      {1, [%{used: used}]} when used <= limit -> {:ok, :pass}
      {0, []} -> {:error, {:limited, 1}}
      {1, [%{observed_second: second}]} -> {:error, {:limited, @window - rem(second, @window)}}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :unavailable}
  end

  @doc "分批删除超过一天未使用的额度行。"
  def prune do
    stale =
      from(bucket in __MODULE__,
        where:
          bucket.observed_second <
            fragment("floor(extract(epoch from statement_timestamp()) - 86400)::bigint"),
        order_by: bucket.observed_second,
        limit: 1000,
        lock: "FOR UPDATE SKIP LOCKED",
        select: %{bucket_type: bucket.bucket_type, bucket_id: bucket.bucket_id}
      )

    {count, _} =
      Repo.delete_all(
        from(bucket in __MODULE__,
          join: old in subquery(stale),
          on: bucket.bucket_type == old.bucket_type and bucket.bucket_id == old.bucket_id
        )
      )

    {:ok, count}
  end
end
