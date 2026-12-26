defmodule GroupherServer.Search.Pagination do
  @moduledoc """
  可信入口选择分页配置。社区范围只参与授权和过滤。

      全局 / 列表 / Monitor -> 解析输入 -> 领域 Pagi 校验并补默认值
      索引全文 -> 平台 Cursor 校验 -> 候选读取
      suggest -> 禁止分页
  """

  alias GroupherServer.Pagi
  alias Pagi.Params
  alias Helper.ORM.Pagi.Config

  @type entry :: :global | :index | :suggest | {:list, Config.t() | nil} | {:monitor, Config.t()}
  @type page :: %{params: Params.t() | nil, config: Config.t() | nil}

  @doc """
  解析独立的分页输入。直接路径的 config 为 nil 时，领域调用须省略 config 选项。
  索引路径返回已校验的 Cursor，候选确认不再分页。
  """
  @spec prepare(entry(), Params.input()) :: {:ok, page() | :unpaged} | {:error, term()}
  def prepare(:suggest, nil), do: {:ok, :unpaged}

  def prepare(:index, input) do
    config = %{Config.default() | api: :cursor}

    with {:ok, params} <- Pagi.from_input(input, config.default_size),
         {:ok, cursor} <- Pagi.validate(params, config, false) do
      case cursor do
        %Params.Cursor{} -> {:ok, %{params: cursor, config: config}}
        %Params.Offset{} -> {:error, :unsupported_pagination}
      end
    end
  end

  def prepare(entry, input) when entry in [:global, {:list, nil}] do
    case Pagi.from_input(input, Pagi.platform_default_size()) do
      {:ok, params} -> {:ok, %{params: params, config: nil}}
      {:error, _} = error -> error
    end
  end

  def prepare({entry, %Config{} = config}, input) when entry in [:list, :monitor] do
    with {:ok, :pass} <- Config.validate(config),
         {:ok, params} <- Pagi.from_input(input, config.default_size) do
      {:ok, %{params: params, config: config}}
    end
  end

  def prepare(_, _), do: {:error, Pagi.invalid_config_context()}
end
