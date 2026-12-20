defmodule GroupherServer.Monitor.Findings.Detector do
  @moduledoc """
  Detector 使用稳定时间窗计算候选，并从同一次成功计算的引用取得证据。

      Detection window -> candidates -> Finding and evidence
  """

  alias GroupherServer.Monitor
  alias Monitor.Findings.{Window, Model.Finding}

  @type candidate :: %{
          required(:source) => String.t(),
          required(:component) => String.t(),
          required(:reason) => String.t(),
          required(:title) => String.t(),
          required(:occurrences) => pos_integer(),
          required(:metrics) => map(),
          required(:evidence_refs) => [Ecto.UUID.t()],
          optional(:evidence_metadata) => map(),
          required(:first_seen_at) => DateTime.t(),
          required(:last_seen_at) => DateTime.t(),
          optional(:ratio_ppm) => non_neg_integer()
        }

  @callback key() :: String.t()
  @callback version() :: pos_integer()
  @callback detect(Window.t(), map()) ::
              {:ok,
               %{
                 groups: [map()],
                 policy: map(),
                 validity: :valid | :insufficient | :unavailable,
                 sample_count: non_neg_integer()
               }}
              | {:error, term()}
  @callback evidence(Window.scope(), Finding.t(), map()) :: {:ok, map()} | {:error, term()}
end
