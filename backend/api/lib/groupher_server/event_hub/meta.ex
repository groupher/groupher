defmodule GroupherServer.EventHub.Meta do
  @moduledoc """
  操作身份、直接来源和原发生时间。

      父事件 -> 派生元数据 -> 子事件
  """
  @enforce_keys [:operation_ref, :occurred_at]
  defstruct @enforce_keys ++
              [:causation_id, :suboperation_ref, :event_id, :type, :payload_version, :item_key]

  @type t :: %__MODULE__{
          operation_ref: String.t(),
          occurred_at: DateTime.t(),
          event_id: String.t() | nil,
          type: atom(),
          payload_version: pos_integer() | nil,
          item_key: String.t() | nil,
          suboperation_ref: String.t() | nil,
          causation_id: String.t() | nil
        }

  @doc "继承操作身份，记录直接父事件。"
  def derived(
        %GroupherServer.EventHub.Event{id: id, meta: %__MODULE__{} = meta},
        %DateTime{} = time
      ) do
    %__MODULE__{operation_ref: meta.operation_ref, causation_id: id, occurred_at: time}
  end
end
