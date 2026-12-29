defmodule GroupherServer.Test.Monitor.ApiDetectorContractTest do
  use ExUnit.Case, async: true
  alias GroupherServer.Monitor
  alias Monitor.Findings.{ApiRules, Presentation}
  alias GroupherServerWeb.Schema

  test "检测操作注册表与真正开放 API 字段一致，客户端别名不扩充分组" do
    actual =
      for root <- [:query, :mutation],
          {name, field} <- Absinthe.Schema.lookup_type(Schema, root).fields,
          not is_nil(Schema.PublicContract.api_field_action(root, field, Schema)),
          do: "#{root}.#{name}"

    assert Enum.sort(actual) == Enum.sort(ApiRules.operations() -- ["mixed"])
    assert ApiRules.maximum_groups(:server) == 1
    assert ApiRules.maximum_groups(:execution) == length(ApiRules.operations())
  end

  test "四规则共享严重度与请求或决定影响单位，临界值含等号" do
    for {detector, type, category, unit} <- [
          {"api_server_error_rate", :server, :api_server, :requests},
          {"api_execution_failure_rate", :execution, :api_execution, :requests},
          {"api_authorization_rate", :authorization, :api_authorization, :decisions},
          {"api_slow_request", :slow, :api_performance, :requests}
        ] do
      {trigger, _} = ApiRules.thresholds(type)
      finding = %{detector: detector, occurrences: 6, ratio_ppm: trigger * 2}

      assert %{category: ^category, severity: :high, impact: %{count: 6, unit: ^unit}} =
               Presentation.describe(finding)

      assert %{severity: :warning} =
               Presentation.describe(%{finding | ratio_ppm: trigger * 2 - 1})
    end
  end
end
