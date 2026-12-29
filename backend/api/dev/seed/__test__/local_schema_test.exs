Code.require_file("seed_helper.exs", __DIR__)
Code.require_file("../local_schema.ex", __DIR__)

defmodule GroupherServer.Seed.LocalSchemaTest do
  use GroupherServer.TestMate, async: false

  test "lord初始化文档匹配私有Schema，测试/非托管环境仍在数据库写入前被拒绝" do
    source =
      File.read!(Path.expand("../../../sdk/dev/gql/grant_seed_community_lord.gql", __DIR__))

    assert {:ok, %{errors: [%{message: "local_test_environment_required"}]}} =
             Absinthe.run(source, GroupherServer.Seed.LocalSchema,
               variables: %{"run" => "fixture-test", "alias" => "owner", "community" => "home"}
             )
  end
end
