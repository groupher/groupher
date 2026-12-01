Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.HomeTest do
  use GroupherServer.TestMate, async: false

  test "home preparation preserves the managed shared seed result" do
    assert {:ok, %{slug: "home"}} =
             GroupherServer.Seed.Home.Prepare.run(fn -> {:ok, %{slug: "home"}} end)
  end
end
