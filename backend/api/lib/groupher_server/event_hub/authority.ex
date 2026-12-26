defmodule GroupherServer.EventHub.Authority do
  @moduledoc """
  恢复、查询和保留策略的受控装配。未装配时拒绝管理操作。

      本地测试装配 -> 权限复核 -> 领域证据
  """

  @doc false
  def owner do
    case configured_owner() do
      module when is_atom(module) and not is_nil(module) ->
        callbacks = [authorize: 3, admit: 3, recoverable: 2, retention: 1, dependency: 3]

        if Code.ensure_loaded?(module) and
             Enum.all?(callbacks, fn {name, arity} -> function_exported?(module, name, arity) end) do
          {:ok, module}
        else
          {:error, :unauthorized}
        end

      _ ->
        {:error, :unauthorized}
    end
  end

  defp configured_owner do
    Application.get_env(:groupher_server, :event_hub_authority, fixture_owner())
  end

  if Mix.env() == :test do
    defp fixture_owner, do: Application.get_env(:groupher_server, :event_hub_test_owner)
  else
    defp fixture_owner, do: nil
  end
end
