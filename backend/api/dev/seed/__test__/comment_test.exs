for file <- ["seed/run.ex", "seed/comment/create.ex"] do
  Code.require_file("../../" <> file, __DIR__)
end

defmodule GroupherServer.Seed.CommentTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Accounts, Repo, Seed}
  alias Accounts.Model.OauthProvider

  @tag :seed_directory_discovery
  test "comment keys retain the command identity and reject changed input" do
    {community, _, _, owner} = mock_article(:post)
    register(owner)

    input = %{
      "alias" => "owner",
      "community" => community.slug,
      "thread" => "post",
      "article" => "1",
      "key" => "first-comment",
      "markdown" => "Hello"
    }

    assert {:ok, first} =
             Repo.transact_result(fn ->
               Seed.Comment.Create.prepare("article-fixture-test", input)
             end)

    assert {:ok, again} =
             Repo.transact_result(fn ->
               Seed.Comment.Create.prepare("article-fixture-test", input)
             end)

    assert first.command.commandId == again.command.commandId
    assert first.command.target.article.innerId == "1"

    assert {:error, :local_test_comment_fixture_conflict} =
             Repo.transact_result(fn ->
               Seed.Comment.Create.prepare(
                 "article-fixture-test",
                 Map.put(input, "markdown", "Changed")
               )
             end)
  end

  defp register(user) do
    Repo.insert!(%OauthProvider{
      provider: "local-test-user-v1",
      provider_id: "article-fixture-test/owner",
      user_id: user.id,
      public_ref: "oauth_" <> Ecto.UUID.generate(),
      raw: %{
        "tool" => "local-test-user-v1",
        "run" => "article-fixture-test",
        "alias" => "owner",
        "status" => "active",
        "communities" => []
      }
    })
  end
end
