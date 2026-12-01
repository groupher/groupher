Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.CommunityTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.CMS
  alias GroupherServer.Repo
  import GroupherServer.Seed.TestSupport, only: [register: 2, register: 3]

  test "community fixture records owner membership and rejects conflicting reuse" do
    {:ok, owner} = db_insert(:user)
    register(owner, "owner")
    input = %{"owner" => "owner", "slug" => "seed-test-community", "title" => "Seed test"}

    assert {:ok, created} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-test", input)
             end)

    assert {:ok, repeated} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-test", input)
             end)

    assert created.communityRef == repeated.communityRef

    unique_error =
      %CMS.Model.Community{}
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.add_error(:slug, "has already been taken",
        constraint: :unique,
        constraint_name: "communities_raw_index"
      )

    assert {:error, :local_test_community_collision} =
             GroupherServer.Seed.Community.Create.resolve_slug_conflict(
               {:error, {:pipeline_rejection, unique_error}},
               input
             )

    assert {:error, :local_test_key_conflict} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-test", %{
                 input
                 | "title" => "Changed"
               })
             end)

    assert {:ok, %{status: "cleaned", communities_retained: retained}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert Enum.all?(GroupherServer.Seed.Run.bindings("fixture-test"), fn binding ->
             binding.raw["status"] == "closed" and binding.raw["cleanup_status"] == "cleaned" and
               binding.raw["cleanup_report"]["pending_requests"] == 0
           end)

    assert [%{slug: "seed-test-community", lifecycle: :archived}] = retained

    assert {:error, {:slug_retained, :archived}} =
             GroupherServer.Seed.Community.Create.resolve_slug_conflict(
               {:error, unique_error},
               input
             )

    other_error =
      Ecto.Changeset.add_error(Ecto.Changeset.change(%CMS.Model.Community{}), :title, "bad")

    assert {:error, ^other_error} =
             GroupherServer.Seed.Community.Create.resolve_slug_conflict(
               {:error, other_error},
               input
             )

    assert Repo.get_by!(CMS.Model.CommunityAdmin, user_id: owner.id).id == created.admin.memberId

    {:ok, next_owner} = db_insert(:user)
    register(next_owner, "owner", "fixture-next")

    assert {:error, {:slug_retained, :archived}} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-next", input)
             end)

    assert {:ok, next} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-next", %{
                 input
                 | "slug" => "seed-test-community-next"
               })
             end)

    assert next.communityRef != created.communityRef
  end

  test "a run owner can request destruction and retry the same operation" do
    {:ok, owner} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    register(owner, "owner")
    register(stranger, "stranger")

    assert {:ok, created} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-test", %{
                 "owner" => "owner",
                 "slug" => "seed-request-destroy"
               })
             end)

    input = %{"by" => "owner", "slug" => "seed-request-destroy"}

    assert {:ok, first} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.RequestDestroy.run("fixture-test", input)
             end)

    assert first.communityRef == created.communityRef
    assert first.lifecycle == :archived

    assert {:ok, ^first} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.RequestDestroy.run("fixture-test", input)
             end)

    assert {:error, :local_test_community_not_owned} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.RequestDestroy.run("fixture-test", %{
                 input
                 | "by" => "stranger"
               })
             end)
  end
end
