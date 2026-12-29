Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.GraphQLOperationsTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Seed
  alias Seed.{GraphQLOperations, Run, TestSupport}

  test "仅隔离收件箱的本轮成员创建结果携带数字身份" do
    run = "e2e-12345678-abc"
    {:ok, user} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    binding = TestSupport.register(user, "member", run)
    owner = TestSupport.register(other, "owner", run)

    variables = %{
      "SCENARIO_INBOX" => "1",
      "CI" => "true",
      "GITHUB_ACTIONS" => "true",
      "GROUPHER_E2E_SEED" => "1",
      "RUNNER_ENVIRONMENT" => "github-hosted",
      "GITHUB_JOB" => "scenarios"
    }

    assert {:ok, current, ^binding} = Run.user(run, "member")
    assert current.id == user.id
    assert current.login == user.login
    assert {:error, _} = Run.user("e2e-12345678-def", "member")
    assert %{id: id, login: login} = Seed.User.Create.present(user, binding, variables)
    assert id == to_string(user.id)
    assert login == user.login
    refute Map.has_key?(Seed.User.Create.present(other, owner, variables), :id)
    refute Map.has_key?(Seed.User.Create.present(other, binding, variables), :id)

    for key <- Map.keys(variables) do
      refute Map.has_key?(
               Seed.User.Create.present(user, binding, Map.delete(variables, key)),
               :id
             )
    end
  end

  test "checking another user's token does not reserve the key, and preparation creates no community" do
    {:ok, user} = db_insert(:user)
    TestSupport.register(user, "owner")

    input = %{
      "operation" => "community.create",
      "alias" => "owner",
      "slug" => "sdk-owned",
      "login" => user.login
    }

    assert {:error, :local_test_token_user_mismatch} =
             GraphQLOperations.prepare("fixture-test", %{input | "login" => "someone-else"})

    assert {:ok, _, binding} = Run.user("fixture-test", "owner")
    refute binding.raw["sdk_operations"]
    assert {:ok, %{variables: vars}} = GraphQLOperations.prepare("fixture-test", input)
    assert {:ok, %{variables: ^vars}} = GraphQLOperations.prepare("fixture-test", input)
    assert is_binary(vars["commandId"])
    refute GroupherServer.Repo.get_by(GroupherServer.CMS.Model.Community, slug: input["slug"])

    assert {:error, :local_test_key_conflict} =
             GraphQLOperations.prepare("fixture-test", Map.put(input, "title", "Changed"))
  end

  test "a previously managed community keeps its recorded owner and community reference" do
    {:ok, user} = db_insert(:user)
    TestSupport.register(user, "owner")

    assert {:ok, created} =
             GroupherServer.Seed.Community.Create.run("fixture-test", %{
               "owner" => "owner",
               "slug" => "sdk-legacy"
             })

    assert {:ok, %{existing: recovered}} =
             GraphQLOperations.prepare("fixture-test", %{
               "operation" => "community.create",
               "alias" => "owner",
               "slug" => "sdk-legacy",
               "login" => user.login
             })

    assert recovered.communityRef == created.communityRef
    assert recovered.admin.memberId == created.admin.memberId
  end
end
