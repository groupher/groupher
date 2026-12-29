defmodule GroupherServer.Test.Analysis.Contribution do
  @moduledoc false

  use GroupherServer.TestMate

  # alias Helper.{Cache, Later, ORM}
  alias GroupherServer.Analysis
  alias Analysis.Contribution.Model.{CommunityContribute, UserContribute}
  alias Helper.Cache

  @community_contribute_days GroupherServer.Analysis.Contribution.Config.community_contribute_days()

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)

    {:ok, ~m(user community)a}
  end

  test "UTC 贡献窗口保留月末、闰日和自然日边界", ~m(user)a do
    anchor = ~D[2024-03-31]

    for {window, start} <- [
          {[months: 1], ~U[2024-02-29 00:00:00Z]},
          {[days: 30], ~U[2024-03-01 00:00:00Z]}
        ] do
      stop = ~U[2024-04-01 00:00:00Z]

      records =
        [DateTime.add(start, -1), start, ~U[2024-03-31 12:00:00Z], DateTime.add(stop, -1), stop]
        |> Enum.with_index()
        |> Enum.map(fn {time, index} ->
          %{
            user_id: user.id,
            date: Date.add(anchor, index - 10),
            count: index,
            inserted_at: time,
            updated_at: time
          }
        end)

      Repo.insert_all(UserContribute, records)
      scope = from(c in UserContribute, where: c.user_id == ^user.id)
      query = Helper.QueryBuilder.recent_inserted(scope, window, anchor)
      assert Repo.all(from(c in query, order_by: c.count, select: c.count)) == [1, 2, 3]
      Repo.delete_all(scope)
    end
  end

  describe "[analysis contribution user] " do
    test "recording a missing user contribution returns the standard lookup error" do
      assert {:error, reason} = Helper.ORM.find(User, -1)
      assert {:error, ^reason} = Analysis.make_contribution(%User{id: -1})
    end

    test "list_contributes return empty list when theres no records", ~m(user)a do
      {:ok, contributes} = Analysis.list_contributions_digest(%User{id: user.id})

      assert contributes.records == []
      assert contributes.total_count == 0
    end

    test "list_contributes return proper format ", ~m(user)a do
      Analysis.make_contribution(%User{id: user.id})
      {:ok, contributes} = Analysis.list_contributions_digest(%User{id: user.id})
      # contributes[0]
      assert contributes |> Map.has_key?(:start_date)
      assert contributes |> Map.has_key?(:end_date)
      assert contributes |> Map.has_key?(:total_count)
      assert [:count, :date] == contributes.records |> List.first() |> Map.keys()
    end

    test "should return recent 6 month contributes of a user by default", ~m(user)a do
      six_month_ago = Datetime.today() |> Datetime.shift(months: -6)
      six_more_month_ago = Datetime.shift(six_month_ago, days: -10)

      Repo.insert_all(UserContribute, [
        %{
          user_id: user.id,
          date: six_month_ago,
          count: 1,
          inserted_at: six_month_ago |> Datetime.to_datetime(),
          updated_at: six_month_ago |> Datetime.to_datetime()
        },
        %{
          user_id: user.id,
          date: six_more_month_ago,
          count: 1,
          inserted_at: six_more_month_ago |> Datetime.to_datetime(),
          updated_at: six_more_month_ago |> Datetime.to_datetime()
        }
      ])

      {:ok, contributes} = Analysis.list_contributions_digest(%User{id: user.id})
      assert length(contributes.records) == 1
    end

    test "does not project future-dated user contribution facts", ~m(user)a do
      today = Datetime.today()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Repo.insert_all(UserContribute, [
        %{user_id: user.id, date: today, count: 1, inserted_at: now, updated_at: now},
        %{
          user_id: user.id,
          date: Datetime.shift(today, days: 1),
          count: 100,
          inserted_at: now,
          updated_at: now
        }
      ])

      assert {:ok, %{total_count: 1, records: [%{date: ^today}]}} =
               Analysis.list_contributions_digest(%User{id: user.id})
    end

    test "should update user's embeds contribute", ~m(user)a do
      Analysis.make_contribution(%User{id: user.id})
      {:ok, user} = ORM.find(User, user.id)

      assert user.contributes.total_count == 1
      assert not Enum.empty?(user.contributes.records)
    end

    test "should inserted a contribute when the user not contribute before", ~m(user)a do
      assert {:error, _} = ORM.find_by(UserContribute, user_id: user.id)

      Analysis.make_contribution(%User{id: user.id})
      assert {:ok, contribute} = ORM.find_by(UserContribute, user_id: user.id)

      assert contribute.user_id == user.id
      assert contribute.count == 1
      assert contribute.date == Datetime.today()
    end

    test "should update a contribute when the user has contribute before", ~m(user)a do
      Analysis.make_contribution(%User{id: user.id})
      assert {:ok, first} = ORM.find_by(UserContribute, user_id: user.id)

      assert first.user_id == user.id
      assert first.count == 1

      Analysis.make_contribution(%User{id: user.id})
      assert {:ok, second} = ORM.find_by(UserContribute, user_id: user.id)

      assert second.user_id == user.id
      assert second.count == 2
    end
  end

  describe "[analysis contribution community] " do
    @tag capture_log: true
    test "rolls back the contribution when the community digest write fails", ~m(community)a do
      trigger = "fail_contribution_" <> Integer.to_string(System.unique_integer([:positive]))

      Repo.query!("""
      CREATE FUNCTION cms.#{trigger}() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF NEW.id = #{community.id} AND NEW.contributes_digest IS DISTINCT FROM OLD.contributes_digest THEN
          RAISE EXCEPTION 'injected_contribution_digest_failure';
        END IF;
        RETURN NEW;
      END $$
      """)

      try do
        Repo.query!(
          "CREATE TRIGGER #{trigger} BEFORE UPDATE ON cms.communities FOR EACH ROW EXECUTE FUNCTION cms.#{trigger}()"
        )

        assert {:error,
                %Postgrex.Error{postgres: %{message: "injected_contribution_digest_failure"}}} =
                 Analysis.make_contribution(%Community{id: community.id})

        refute Repo.get_by(CommunityContribute, community_id: community.id)
      after
        Repo.query!("DROP TRIGGER IF EXISTS #{trigger} ON cms.communities")
        Repo.query!("DROP FUNCTION IF EXISTS cms.#{trigger}()")
      end
    end

    test "should inserted a community contribute when create community", ~m(community)a do
      community_id = community.id
      assert {:error, _} = ORM.find_by(CommunityContribute, ~m(community_id)a)

      Analysis.make_contribution(%Community{id: community.id})

      assert {:ok, contribute} = ORM.find_by(CommunityContribute, ~m(community_id)a)

      assert contribute.community_id == community.id
      assert contribute.count == 1
      assert contribute.date == Datetime.today()
    end

    test "should update community's field after contribute being make", ~m(community)a do
      community_id = community.id
      assert {:error, _} = ORM.find_by(CommunityContribute, ~m(community_id)a)

      Analysis.make_contribution(%Community{id: community.id})

      {:ok, community} = ORM.find(Community, community.id)

      assert community.contributes_digest == [
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               0,
               1
             ]
    end

    test "contributions on adjacent UTC dates occupy separate digest days", ~m(community)a do
      today = Date.utc_today()
      yesterday = Date.add(today, -1)
      yesterday_at = DateTime.new!(yesterday, ~T[23:59:59], "Etc/UTC")

      Repo.insert_all(CommunityContribute, [
        %{
          community_id: community.id,
          date: yesterday,
          count: 2,
          inserted_at: yesterday_at,
          updated_at: yesterday_at
        }
      ])

      assert {:ok, _} = Analysis.make_contribution(%Community{id: community.id})
      assert Repo.get_by!(CommunityContribute, community_id: community.id, date: today).count == 1

      assert Repo.get_by!(CommunityContribute, community_id: community.id, date: yesterday).count ==
               2

      assert Enum.take(Repo.get!(Community, community.id).contributes_digest, -2) == [2, 1]
    end

    test "should update a contribute when make communityContribute before", ~m(community)a do
      community_id = community.id

      Analysis.make_contribution(%Community{id: community.id})

      assert {:ok, first} = ORM.find_by(CommunityContribute, ~m(community_id)a)

      assert first.community_id == community.id
      assert first.count == 1

      Analysis.make_contribution(%Community{id: community.id})

      assert {:ok, second} = ORM.find_by(CommunityContribute, ~m(community_id)a)

      assert second.community_id == community.id
      assert second.count == 2
    end

    test "should return recent #{@community_contribute_days} days community contributes by default",
         ~m(community)a do
      days_ago = Datetime.today() |> Datetime.shift(days: -@community_contribute_days)
      more_days_ago = Datetime.shift(days_ago, days: -1)

      Repo.insert_all(CommunityContribute, [
        %{
          community_id: community.id,
          date: days_ago,
          count: 1,
          inserted_at: days_ago |> Datetime.to_datetime(),
          updated_at: days_ago |> Datetime.to_datetime()
        },
        %{
          community_id: community.id,
          date: more_days_ago,
          count: 1,
          inserted_at: more_days_ago |> Datetime.to_datetime(),
          updated_at: more_days_ago |> Datetime.to_datetime()
        }
      ])

      {:ok, contributes} = Analysis.list_contributions_digest(%Community{id: community.id})
      assert length(contributes) == @community_contribute_days + 1
    end

    test "the contributes data should be cached after first query", ~m(community)a do
      scope = Cache.scope(:community_contributes, community.id)
      assert {:error, nil} = Cache.get(:common, scope)

      {:ok, contributes} = Analysis.list_contributions_digest(%Community{id: community.id})
      {:ok, cached_contributes} = Cache.get(:common, scope)

      assert contributes == cached_contributes
    end

    test "typed background jobs should be skipped in test sandbox", ~m(community)a do
      assert {:ok, :pass} = GroupherServer.Jobs.contribution_cache(community.id)
    end

    test "cache should be update after make contributes", ~m(community)a do
      scope = Cache.scope(:community_contributes, community.id)
      assert {:error, nil} = Cache.get(:common, scope)

      Analysis.make_contribution(%Community{id: community.id})
    end
  end
end
