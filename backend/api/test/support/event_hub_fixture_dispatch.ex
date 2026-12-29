if Application.compile_env(:groupher_server, :env) == :test do
  defmodule GroupherServer.Test.EventHub.FixtureDispatch do
    @moduledoc """
    仅测试构建加载临时声明及留存策略。正式装配使用固定模块清单。

        测试声明 -> 临时验证器或留存 owner -> 隔离结果
    """

    def declaration(module), do: module.__event_hub__()
    def validate(module, validator, payload), do: apply(module, validator, [payload])
    def admit(owner, contract, key, meta), do: owner.admit(contract, key, meta)
  end
end
