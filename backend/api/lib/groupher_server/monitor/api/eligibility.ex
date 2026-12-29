defmodule GroupherServer.Monitor.API.Eligibility do
  @moduledoc """
  API 摘要、趋势与检测共用的样本资格。HTTP、执行、耗时和阶段各自判定。

      可见完成记录 -> 指标资格 -> 分子 / 分母 / 稳定证据
  """
  import Ecto.Query

  @doc "有效 HTTP 状态只来自已完成记录；调用方先应用完成可见范围。"
  defmacro http_sample(row) do
    quote do
      unquote(row).status >= 100 and unquote(row).status <= 599
    end
  end

  @doc "执行分母排除 5xx、未执行与未知结果，不能通过 HTTP 200 推断成功。"
  defmacro execution_sample(row) do
    quote do
      unquote(row).status >= 100 and unquote(row).status < 500 and
        unquote(row).execution_status in ["succeeded", "partial_failed", "failed"]
    end
  end

  @doc "部分失败与全部失败各按请求计一次。"
  defmacro execution_failure(row) do
    quote do
      unquote(row).status >= 100 and unquote(row).status < 500 and
        unquote(row).execution_status in ["partial_failed", "failed"]
    end
  end

  @doc "耗时 0 有效，缺失及负值不参与。"
  defmacro duration_sample(row) do
    quote do
      not is_nil(unquote(row).duration_ms) and unquote(row).duration_ms >= 0
    end
  end

  @doc "首版只有完整记录允许和拒绝的根字段授权阶段支持拒绝率。"
  defmacro authorization_sample(row) do
    quote do
      unquote(row).mode == :api and unquote(row).stage == "field_authorization" and
        unquote(row).result in ["allow", "deny"]
    end
  end

  @doc "将共享资格应用到已限定来源、范围和窗口的查询。"
  def qualify(query, :http), do: where(query, [r], http_sample(r))
  def qualify(query, :execution), do: where(query, [r], execution_sample(r))
  def qualify(query, :duration), do: where(query, [r], duration_sample(r))
  def qualify(query, :authorization), do: where(query, [r], authorization_sample(r))

  @doc "按合格分子分母输出百万分比；零分母未知。"
  def ratio(numerator, denominator)
      when is_integer(numerator) and is_integer(denominator) and numerator >= 0 and
             denominator > 0 and numerator <= denominator do
    {:ok, div(numerator * 1_000_000, denominator)}
  end

  def ratio(0, 0), do: {:ok, nil}
  def ratio(_, _), do: {:error, :invalid_api_metric_sample}
end
