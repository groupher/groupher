defmodule GroupherServer.CMS.Import.Staging.Persist do
  @moduledoc """
  锁定本批条目，批量写入正文与结果。所有操作加入调用方事务。

      核对单元范围 -> 锁定条目 -> 按批写入正文和结果
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.Model.Job.{Body, Item}

  @types %{
    id: :id,
    content_status: :string,
    result_digest: :string,
    body_hash: :string,
    error_code: :string,
    error_message: :string,
    error_stage: :string,
    skip_code: :string
  }

  def scope(job, key) do
    from(item in Item,
      where:
        item.job_id == ^job.id and item.plan_revision == ^key.plan_revision and
          item.unit_id == ^key.unit_id
    )
  end

  def prepare(job, key, rows) do
    keys = Enum.map(rows, & &1.key)

    items =
      scope(job, key)
      |> where([item], item.content_key in ^keys)
      |> order_by([item], item.content_key)
      |> lock("FOR UPDATE")
      |> Repo.all()
      |> Map.new(&{&1.content_key, &1})

    if map_size(items) == length(rows) do
      classify(rows, items)
    else
      {:error, :import_input_invalid}
    end
  end

  defp classify(rows, items) do
    Enum.reduce_while(rows, {:ok, [], []}, fn row, {:ok, changes, replayed} ->
      item = Map.fetch!(items, row.key)

      cond do
        item.source_digest != row.source_digest ->
          {:halt, {:error, :import_intent_conflict}}

        item.content_status == :pending and is_nil(item.result_digest) ->
          {:cont, {:ok, [Map.put(row, :id, item.id) | changes], replayed}}

        item.content_status == row.outcome.status and item.result_digest == row.result_digest ->
          {:cont, {:ok, changes, [row.key | replayed]}}

        true ->
          {:halt, {:error, :import_intent_conflict}}
      end
    end)
    |> case do
      {:ok, changes, replayed} -> {:ok, Enum.reverse(changes), Enum.reverse(replayed)}
      error -> error
    end
  end

  def write(job, key, rows) do
    now = DateTime.utc_now(:second)

    with {:ok, :pass} <- insert_bodies(job, rows, now),
         {:ok, :pass} <- update_items(job, key, rows, now) do
      {:ok, :pass}
    end
  end

  defp insert_bodies(job, rows, now) do
    bodies =
      for %{id: id, outcome: %{status: :ready, body: body, body_hash: hash, size: size}} <- rows do
        %{
          job_id: job.id,
          job_item_id: id,
          body_bag: body,
          body_hash: hash,
          body_size_bytes: size,
          inserted_at: now,
          updated_at: now
        }
      end

    case bodies do
      [] ->
        {:ok, :pass}

      _ ->
        {count, inserted} = Repo.insert_all(Body, bodies, returning: [:job_item_id])
        expected = MapSet.new(bodies, & &1.job_item_id)
        actual = MapSet.new(inserted, & &1.job_item_id)
        verify(count, expected, actual)
    end
  end

  defp update_items(job, key, rows, now) do
    changes = Enum.map(rows, &changes/1)

    query =
      from(item in scope(job, key),
        join: value in values(changes, @types),
        on: item.id == value.id,
        where: item.content_status == :pending and is_nil(item.result_digest),
        update: [
          set: [
            content_status: fragment("?", value.content_status),
            result_digest: value.result_digest,
            body_hash: value.body_hash,
            skip_code: value.skip_code,
            error_code: value.error_code,
            error_message: value.error_message,
            error_stage: value.error_stage,
            updated_at: ^now
          ]
        ],
        select: item.id
      )

    {count, ids} = Repo.update_all(query, [])
    verify(count, MapSet.new(rows, & &1.id), MapSet.new(ids))
  end

  defp changes(row) do
    outcome = row.outcome

    %{
      id: row.id,
      content_status: Atom.to_string(outcome.status),
      result_digest: row.result_digest,
      body_hash: outcome[:body_hash],
      skip_code: outcome[:skip_code],
      error_code: outcome[:error_code],
      error_message: outcome[:error_message],
      error_stage: outcome[:error_stage]
    }
  end

  defp verify(count, expected, actual) do
    if count == MapSet.size(expected) and expected == actual do
      {:ok, :pass}
    else
      {:error, :import_intent_conflict}
    end
  end
end
