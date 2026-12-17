defmodule GroupherServer.Test.Query.CMS.CommunityLoggerTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Observer, Passport}
  alias GroupherServerWeb.Schema

  @query """
  query($community: String!, $filter: CommunityLogFilter) {
    pagedCommunityLogs(community: $community, filter: $filter) {
      entries { eventId event level httpRequestId }
      hasNextPage
    }
    communityLogStats(community: $community, filter: $filter) { retainedAfter buckets { day info warning error } }
  }
  """

  test "显式 null filter 与省略筛选一样可读列表、统计和详情" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    {:ok, event} =
      Observer.diagnostic_record(%{
        community_id: community.id,
        component: "command",
        event: "command.committed",
        level: "info",
        outcome: "completed",
        occurred_at: DateTime.add(DateTime.utc_now(), -60, :second)
      })

    query =
      "query($community:String!,$id:ID!){pagedCommunityLogs(community:$community,filter:null){entries{eventId}} communityLogStats(community:$community,filter:null){retainedAfter} communityLog(community:$community,eventId:$id,filter:null){eventId}}"

    assert {:ok, %{data: data}} =
             Absinthe.run(query, Schema,
               variables: %{"community" => community.slug, "id" => event.event_id},
               context: %{cur_user: owner}
             )

    assert [%{"eventId" => id}] = data["pagedCommunityLogs"]["entries"]
    assert id == event.event_id
    assert data["communityLog"]["eventId"] == event.event_id
    assert is_binary(data["communityLogStats"]["retainedAfter"])
  end

  test "社区所有者可以查询本社区列表及统计，普通用户被拒绝" do
    {:ok, owner} = db_insert(:user)
    {:ok, member} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    {:ok, event} =
      Observer.diagnostic_record(%{
        community_id: community.id,
        component: "command",
        event: "command.completed",
        level: "info",
        outcome: "committed",
        occurred_at:
          DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
      })

    variables = %{"community" => community.slug}

    assert {:ok, %{data: data}} =
             Absinthe.run(@query, Schema, variables: variables, context: %{cur_user: owner})

    assert [%{"eventId" => id}] = data["pagedCommunityLogs"]["entries"]
    assert id == event.event_id
    assert is_binary(data["communityLogStats"]["retainedAfter"])
    assert Enum.sum(Enum.map(data["communityLogStats"]["buckets"], & &1["info"])) == 1

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(@query, Schema, variables: variables, context: %{cur_user: member})
  end

  test "兄弟字段及别名各自执行社区授权" do
    {:ok, owner} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(stranger)

    query = """
    query($allowed: String!, $denied: String!) {
      allowed: pagedCommunityLogs(community: $allowed) { hasNextPage }
      denied: pagedCommunityLogs(community: $denied) { hasNextPage }
      again: pagedCommunityLogs(community: $allowed) { hasNextPage }
    }
    """

    assert {:ok, %{data: data, errors: [%{path: ["denied"]}]}} =
             Absinthe.run(query, Schema,
               variables: %{"allowed" => community.slug, "denied" => other.slug},
               context: %{cur_user: owner}
             )

    assert data["allowed"] == %{"hasNextPage" => false}
    assert data["again"] == data["allowed"]
    assert data["denied"] == nil
  end

  test "同一 GraphQL operation 中两个社区和平台字段使用独立授权事实" do
    {:ok, owner} = db_insert(:user)
    {:ok, another_owner} = db_insert(:user)
    {:ok, platform} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(another_owner)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: platform.id,
      permissions: %{"logger.platform.read" => true}
    })

    query = """
    query($one: String!, $two: String!) {
      one: pagedCommunityLogs(community: $one) { hasNextPage }
      two: pagedCommunityLogs(community: $two) { hasNextPage }
      platform: pagedPlatformLogs { hasNextPage }
      __typename
    }
    """

    for {actor, allowed} <- [{owner, "one"}, {another_owner, "two"}, {platform, "platform"}] do
      assert {:ok, %{data: data, errors: errors}} =
               Absinthe.run(query, Schema,
                 variables: %{"one" => community.slug, "two" => other.slug},
                 context: %{cur_user: actor}
               )

      assert data[allowed] == %{"hasNextPage" => false}
      assert is_binary(data["__typename"])
      denied = ["one", "two", "platform"] -- [allowed]
      assert Enum.sort(Enum.map(errors, &hd(&1.path))) == Enum.sort(denied)
      assert Enum.all?(denied, &is_nil(data[&1]))
    end
  end

  test "外社区 ID 和不存在 ID 返回相同不可见结果" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)

    {:ok, event} =
      Observer.diagnostic_record(%{
        community_id: other.id,
        component: "command",
        event: "command.completed",
        outcome: "committed",
        level: "info",
        occurred_at:
          DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
      })

    query =
      "query($community: String!, $id: ID!) { communityLog(community: $community, eventId: $id) { eventId } }"

    for id <- [event.event_id, Ecto.UUID.generate()] do
      assert {:ok, %{data: %{"communityLog" => nil}}} =
               Absinthe.run(query, Schema,
                 variables: %{"community" => community.slug, "id" => id},
                 context: %{cur_user: owner}
               )
    end
  end

  test "基础日志权不授予按 login 检索" do
    {:ok, owner} = db_insert(:user)
    {:ok, admin} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    Repo.insert!(
      CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
        community_id: community.id,
        user_id: admin.id,
        is_lord: false,
        permissions: %{"logger.read" => true}
      })
    )

    assert {:ok, %{data: %{"pagedCommunityLogs" => _}}} =
             Absinthe.run(
               "query($community: String!) { pagedCommunityLogs(community: $community) { hasNextPage } }",
               Schema,
               variables: %{"community" => community.slug},
               context: %{cur_user: admin}
             )

    for query <- [
          "query($community: String!, $filter: CommunityLogFilter) { pagedCommunityLogs(community: $community, filter: $filter) { entries { eventId } } }",
          "query($community: String!, $filter: CommunityLogFilter) { communityLogStats(community: $community, filter: $filter) { retainedAfter buckets { info } } }"
        ] do
      assert {:ok, %{errors: [_ | _]}} =
               Absinthe.run(query, Schema,
                 variables: %{
                   "community" => community.slug,
                   "filter" => %{"login" => owner.login}
                 },
                 context: %{cur_user: admin}
               )
    end
  end
end
