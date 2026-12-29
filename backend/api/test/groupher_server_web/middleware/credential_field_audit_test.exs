defmodule GroupherServerWeb.Middleware.CredentialFieldAuditTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Auth
  alias Auth.Actor
  alias GroupherServerWeb.Middleware.CredentialFieldAudit

  test "API denies a matching grant without an approved operation" do
    action = "analysis.web.read"

    actor = %Actor{
      user: %{id: 1},
      credential: %{id: 1, type: :manual},
      grants: [
        %{community: %{slug: "empty"}, permissions: %{}},
        %{community: %{slug: "allowed"}, permissions: %{action => true}}
      ]
    }

    resolution = %Absinthe.Resolution{context: %{api_request: true, actor: actor}, private: %{}}

    assert %{state: :resolved, errors: [_]} =
             CredentialFieldAudit.call(
               %{resolution | arguments: %{community: "allowed"}},
               {:begin, action}
             )

    for community <- ["empty", "missing"] do
      assert %{state: :resolved, errors: [_]} =
               CredentialFieldAudit.call(
                 %{resolution | arguments: %{community: community}},
                 {:begin, action}
               )
    end
  end
end
