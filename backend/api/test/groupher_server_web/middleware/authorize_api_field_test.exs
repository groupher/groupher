defmodule GroupherServerWeb.Middleware.AuthorizeApiFieldTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Auth
  alias Auth.Actor
  alias GroupherServerWeb.Middleware.AuthorizeApiField

  test "API admission uses the actor's grants without prior audit middleware" do
    action = "analysis.web.read"

    actor = %Actor{
      user: %{id: 1},
      credential: %{id: 1},
      grants: [
        %{community: %{slug: "empty"}, permissions: %{}},
        %{community: %{slug: "allowed"}, permissions: %{action => true}}
      ]
    }

    resolution = %Absinthe.Resolution{context: %{api_request: true, actor: actor}, private: %{}}

    assert %{state: :unresolved, errors: []} =
             AuthorizeApiField.call(%{resolution | arguments: %{community: "allowed"}}, action)

    for community <- ["empty", "missing"] do
      assert %{state: :resolved, errors: [_]} =
               AuthorizeApiField.call(%{resolution | arguments: %{community: community}}, action)
    end
  end
end
