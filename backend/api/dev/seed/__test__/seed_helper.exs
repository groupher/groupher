# Load fixture helpers only into this test VM; production compilation excludes dev/.
for file <- [
      "seed/run.ex",
      "seed/target.ex",
      "local_test_users.ex",
      "local_test_users/communities.ex",
      "seed/article/create.ex",
      "local_test_users/grants.ex",
      "seed/comment/create.ex",
      "seed/cleanup/run.ex",
      "seed/admin/invite.ex",
      "seed/admin/accept.ex",
      "seed/admin/membership.ex",
      "seed/admin/set_permissions.ex",
      "seed/admin/remove.ex",
      "seed/community/create.ex",
      "seed/community/request_destroy.ex",
      "seed/home/prepare.ex",
      "seed/graphql_operations.ex",
      "seed/user/create.ex",
      "seed/cases/theme_edit_permission.ex",
      "seed/cases/admin_invitation.ex"
    ] do
  Code.require_file("../../" <> file, __DIR__)
end

defmodule GroupherServer.Seed.TestSupport do
  alias GroupherServer.Repo
  alias GroupherServer.Accounts.Model.OauthProvider

  def register(user, name, run \\ "fixture-test") do
    Repo.insert!(%OauthProvider{
      provider: "local-test-user-v1",
      provider_id: "#{run}/#{name}",
      user_id: user.id,
      public_ref: "oauth_" <> Ecto.UUID.generate(),
      raw: %{
        "tool" => "local-test-user-v1",
        "run" => run,
        "alias" => name,
        "status" => "active",
        "communities" => []
      }
    })
  end
end
