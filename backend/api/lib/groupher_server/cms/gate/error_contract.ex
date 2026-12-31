# Generated from gate-error.json by packages/contracts/scripts/generate-gate-error-contract.mjs. Do not edit directly.
defmodule GroupherServer.CMS.Gate.ErrorContract do
  @moduledoc """
  Registers cross-runtime Gate recovery errors.

      gate-error.json -> ErrorCat and frontend error code
  """
  @doc "Registers the binding admission conflict."
  defmacro define_errors do
    quote do
      error(:community_admission_changed,
        code: 4635,
        retryable: true,
        actions: [:retry],
        message_key: "cms.gate.community_admission_changed"
      )
    end
  end
end
