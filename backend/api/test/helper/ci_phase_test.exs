defmodule GroupherServer.Test.CIPhaseTest do
  use ExUnit.Case, async: false

  alias GroupherServer.Test
  alias Test.CIPhase

  setup context do
    path =
      Path.join(
        System.tmp_dir!(),
        "groupher-ci-phase-#{System.unique_integer([:positive])}.jsonl"
      )

    previous = System.get_env("BACKEND_BUSINESS_EVENTS")
    System.put_env("BACKEND_BUSINESS_EVENTS", path)

    on_exit(fn ->
      case previous do
        nil -> System.delete_env("BACKEND_BUSINESS_EVENTS")
        value -> System.put_env("BACKEND_BUSINESS_EVENTS", value)
      end

      File.rm(path)
    end)

    CIPhase.track(context, "native.test")
    {:ok, %{path: path}}
  end

  test "observes successful and failed phases without changing values or exceptions", %{
    path: path
  } do
    assert {:ok, 3} = CIPhase.measure("success", fn -> {:ok, 3} end)

    assert_raise RuntimeError, "original failure", fn ->
      CIPhase.measure("failure", fn -> raise "original failure" end)
    end

    events = path |> File.stream!() |> Enum.map(&JSON.decode!/1)
    assert Enum.any?(events, &(&1["phase"] == "native.test" and &1["event"] == "started"))
    assert Enum.any?(events, &(&1["phase"] == "success" and &1["event"] == "completed"))
    assert Enum.any?(events, &(&1["phase"] == "failure" and &1["event"] == "failed"))

    for row <- events do
      assert row["test"] == Atom.to_string(__ENV__.function |> elem(0))
      assert is_integer(row["atUs"])
      assert row["durationUs"] == nil or row["durationUs"] >= 0
    end
  end
end
