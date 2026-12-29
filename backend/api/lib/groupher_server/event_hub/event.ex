defmodule GroupherServer.EventHub.Event do
  @moduledoc """
  已校验的运行时事实。

      Event -> callback_meta -> Listener
  """
  @enforce_keys [:id, :type, :version, :payload, :meta]
  defstruct @enforce_keys

  @doc "从运行时事件生成回调元数据，身份取自当前事件。"
  def callback_meta(%__MODULE__{
        id: id,
        type: type,
        version: version,
        meta: %GroupherServer.EventHub.Meta{} = meta
      }) do
    %{meta | event_id: id, type: type, payload_version: version}
  end

  @type t :: %__MODULE__{
          id: String.t(),
          type: atom(),
          version: pos_integer(),
          payload: map(),
          meta: GroupherServer.EventHub.Meta.t()
        }
end
