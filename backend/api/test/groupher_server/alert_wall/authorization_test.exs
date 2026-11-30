defmodule GroupherServer.AlertWall.AuthorizationTest do
  use ExUnit.Case, async: true

  alias GroupherServer.AlertWall
  alias AlertWall.Authorization

  test "normalizes only scope loading failures" do
    never_called = fn _, _, _ -> flunk("permission check must not run") end

    assert {:error, %{reason: :permission_denied}} =
             Authorization.check_community(
               nil,
               %{},
               "review.read",
               fn _, _ -> {:error, :invalid_scope} end,
               never_called
             )

    for reason <- [:permission_scope_mismatch, :invalid_scope, :other] do
      assert {:error, ^reason} =
               Authorization.check_community(
                 :actor,
                 :community,
                 "review.read",
                 fn _, _ -> {:ok, :scope} end,
                 fn _, _, _ -> {:error, reason} end
               )
    end

    assert {:error, :other} =
             Authorization.check_community(
               :actor,
               :community,
               "review.read",
               fn _, _ -> {:error, :other} end,
               never_called
             )

    for invalid <- [:error, nil, %{}] do
      assert {:error, %{reason: :permission_denied}} =
               Authorization.check_community(
                 :actor,
                 :community,
                 "review.read",
                 fn _, _ -> invalid end,
                 never_called
               )
    end
  end

  test "rejects an invalid actor before receipt execution" do
    assert {:error, %{reason: :permission_denied}} =
             AlertWall.resolve_item(1, "resolved", 1, nil, Ecto.UUID.generate())

    assert {:error, %{reason: :invalid_item}} =
             AlertWall.resolve_item(0, "resolved", 1, nil, Ecto.UUID.generate())
  end
end
