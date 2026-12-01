defmodule GroupherServer.Test.ReviewBot.CommunityConfigTest do
  @moduledoc "Verifies the community-scoped ReviewBot read boundary."

  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Repo, ReviewBot}
  alias CMS.Model.CommunityAdmin
  alias ReviewBot.Model.ReviewBotConfig

  test "reads only the community policy even when the platform row is absent" do
    {:ok, community} = mock_community()
    {:ok, reviewer} = db_insert(:user)
    grant_review_read(community, reviewer)

    delete_platform_config(:article)

    assert Repo.get_by(ReviewBotConfig, community_id: community.id, subject_type: :article)

    assert {:error, %{reason: :config_not_found}} =
             ReviewBot.get_configs_for_target(community.id, :article)

    {result, queries} =
      capture_sql(fn ->
        ReviewBot.get_community_config(
          %{type: :community, community: community},
          reviewer,
          :article
        )
      end)

    assert {:ok, %ReviewBotConfig{community_id: community_id} = config} = result
    assert community_id == community.id
    assert config.prompt == ""

    config_queries = Enum.filter(queries, &String.contains?(&1, "review_bot_configs"))
    assert length(config_queries) == 1
    refute Enum.any?(config_queries, &String.contains?(&1, "IS NULL"))
  end

  test "a missing community policy is reported without falling back to the platform row" do
    {:ok, community} = mock_community()
    {:ok, reviewer} = db_insert(:user)
    grant_review_read(community, reviewer)

    delete_community_config(community.id, :article)

    platform =
      Repo.one(
        from(config in ReviewBotConfig,
          where: is_nil(config.community_id) and config.subject_type == :article
        )
      )

    unless platform, do: insert_platform_config(:article)

    {result, queries} =
      capture_sql(fn ->
        ReviewBot.get_community_config(
          %{type: :community, community: community},
          reviewer,
          :article
        )
      end)

    assert {:error, %{reason: :config_not_found}} = result

    config_queries = Enum.filter(queries, &String.contains?(&1, "review_bot_configs"))
    assert length(config_queries) == 1
    refute Enum.any?(config_queries, &String.contains?(&1, "IS NULL"))
  end

  test "an empty actor is denied at the community read entry" do
    {:ok, community} = mock_community()

    assert {:error, %{reason: :permission_denied}} =
             ReviewBot.get_community_config(
               %{type: :community, community: community},
               nil,
               :article
             )
  end

  test "an actor without review.read is denied at the community read entry" do
    {:ok, community} = mock_community()
    {:ok, actor} = db_insert(:user)

    assert {:error, %{reason: :permission_denied}} =
             ReviewBot.get_community_config(
               %{type: :community, community: community},
               actor,
               :article
             )
  end

  test "the write entry freezes invalid_config for an empty actor and a platform scope" do
    {:ok, community} = mock_community()
    {:ok, reviewer} = db_insert(:user)
    grant_review_read(community, reviewer)

    attrs = %{review_mode: :immediate, ban_words: [], prompt: ""}

    assert {:error, %{reason: :invalid_config}} =
             ReviewBot.update_config(
               %{type: :community, community: community},
               :article,
               1,
               attrs,
               nil,
               Ecto.UUID.generate()
             )

    assert {:error, %{reason: :invalid_config}} =
             ReviewBot.update_config(
               %{type: :platform},
               :article,
               1,
               attrs,
               reviewer,
               Ecto.UUID.generate()
             )
  end

  test "rejects non-community scopes and invalid subject types" do
    {:ok, community} = mock_community()
    {:ok, reviewer} = db_insert(:user)
    grant_review_read(community, reviewer)

    assert {:error, %{reason: :permission_denied}} =
             ReviewBot.get_community_config(%{type: :platform}, reviewer, :article)

    assert {:error, %{reason: :invalid_config}} =
             ReviewBot.get_community_config(
               %{type: :community, community: community},
               reviewer,
               :other
             )
  end

  defp grant_review_read(community, reviewer) do
    Repo.insert!(
      CommunityAdmin.changeset(%CommunityAdmin{}, %{
        user_id: reviewer.id,
        community_id: community.id,
        permissions: %{"review.read" => true}
      })
    )
  end

  defp delete_platform_config(subject_type) do
    Repo.delete_all(
      from(config in ReviewBotConfig,
        where: is_nil(config.community_id) and config.subject_type == ^subject_type
      )
    )
  end

  defp delete_community_config(community_id, subject_type) do
    Repo.delete_all(
      from(config in ReviewBotConfig,
        where: config.community_id == ^community_id and config.subject_type == ^subject_type
      )
    )
  end

  defp insert_platform_config(subject_type) do
    Repo.insert!(%ReviewBotConfig{
      community_id: nil,
      subject_type: subject_type,
      review_mode: nil,
      ban_words: [],
      prompt: "",
      version: 1
    })
  end

  defp capture_sql(fun) do
    test_pid = self()
    handler_id = "review-bot-sql-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler_id,
      Repo.config()[:telemetry_prefix] ++ [:query],
      fn _event, _measurements, metadata, pid ->
        send(pid, {:sql, metadata.query})
      end,
      test_pid
    )

    try do
      result = fun.()
      {result, collect_sql()}
    after
      :telemetry.detach(handler_id)
    end
  end

  defp collect_sql(acc \\ []) do
    receive do
      {:sql, query} -> collect_sql([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
