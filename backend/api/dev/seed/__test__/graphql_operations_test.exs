Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.GraphQLOperationsTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Seed.{GraphQLOperations, Run, TestSupport}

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
