defmodule GroupherServer.CMS.Command.Receipt.Outcomes do
  @moduledoc """
  按完整 Receipt 身份批量读取确认状态，不向诊断消费者返回结果内容。

      Command Detector -> CMS Receipt outcomes -> PostgreSQL
  """

  import Ecto.Query

  alias GroupherServer.CMS.Model.CommandReceipt
  alias GroupherServer.Repo

  @doc """
  返回每个可定位身份的结果窗口与身份窗口状态。无记录的键由调用方标为无法确认。
  """
  def read(keys, %DateTime{} = as_of) when is_list(keys) do
    outcomes =
      keys
      |> Enum.uniq()
      |> Enum.chunk_every(300)
      |> Enum.flat_map(&batch(&1, as_of))
      |> Map.new()

    {:ok, outcomes}
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:error, :receipt_lookup_unavailable}
  end

  defp batch(keys, as_of) do
    predicates =
      keys
      |> Enum.group_by(fn {type, key, _id} -> {type, key} end, &elem(&1, 2))
      |> Enum.reduce(dynamic(false), fn {{type, key}, ids}, prior ->
        dynamic(
          [r],
          ^prior or
            (r.initiator_type == ^type and r.initiator_key == ^key and r.command_id in ^ids)
        )
      end)

    from(r in CommandReceipt,
      where: ^predicates,
      where: r.inserted_at < ^as_of,
      select:
        {{r.initiator_type, r.initiator_key, r.command_id}, r.operation_ref, r.inserted_at,
         r.expires_at, r.identity_expires_at, not is_nil(r.confirmation)}
    )
    |> Repo.all()
    |> Enum.map(fn {key, ref, inserted_at, result_until, identity_until, confirmed?} ->
      state = classify(as_of, result_until, identity_until, confirmed?)
      {key, %{state: state, operation_ref: ref, inserted_at: inserted_at}}
    end)
  end

  defp classify(as_of, result_until, identity_until, confirmed?) do
    cond do
      DateTime.compare(identity_until || result_until, as_of) != :gt -> :identity_expired
      DateTime.compare(result_until, as_of) != :gt -> :result_expired
      confirmed? -> :confirmed
      true -> :unconfirmed
    end
  end
end
