defmodule GroupherServer.CMS.Command.ConfirmationCodec do
  @moduledoc """
  Defines the codec boundary for durable Command confirmations.

  The codec owns the domain struct and its strict JSON representation. The
  shared Command runner only validates the operation, persists the object and
  decodes it on a completed retry.

  `operations/0` is the complete closed set accepted by the codec. `encode/2`
  must return a JSON-safe string-key object. Both `encode/2` and `decode/2`
  must fail closed with `{:error, reason}` for an unsupported operation, struct
  or payload. On first execution, the optional `execution_result/2` may reuse
  transient fields after strict decode, without changing the persisted payload
  or performing database operations.

      CMS.Command
        -> validate operations/0
        -> encode the domain Confirmation
        -> Receipt JSON
        -> decode the same operation on retry
  """

  @callback operations() :: nonempty_list(atom())
  @callback encode(struct(), atom()) :: {:ok, map()} | {:error, term()}
  @callback decode(map(), atom()) :: {:ok, struct()} | {:error, term()}

  @doc "严格 decode 后可选择复用本次执行的临时字段；不得改变持久数据或执行数据库操作。"
  @callback execution_result(struct(), struct()) :: {:ok, struct()} | {:error, term()}
  @optional_callbacks execution_result: 2
end
