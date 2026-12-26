defmodule GroupherServer.Test.Subs.CommunityCommandsTest do
  @moduledoc "S2.1 的本人选择命令、原回执、域代次及现役关系隔离。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Subs
  alias CMS.Model.{CommandReceipt, Community, CommunityLifecycle, CommunitySubscriber}
  alias Subs.Model.{Condition, ConditionChannel, RuleDomain, Subscription}

  @option %{action: :select, subscription_id: 0, revision: 0}

  setup do
    key = :subs_community_commands
    original = Application.get_env(:groupher_server, key)

    on_exit(fn ->
      if is_nil(original) do
        Application.delete_env(:groupher_server, key)
      else
        Application.put_env(:groupher_server, key, original)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    Application.put_env(:groupher_server, key, true)
    {:ok, community} = mock_community(owner)
    %{community: community, owner: owner, reader: reader}
  end

  test "首次选择、暂停、恢复、取消与重订均按原关系和修订判断", f do
    command_id = Ecto.UUID.generate()

    assert {:ok, %{current: original} = first} =
             Subs.update_community(f.community, f.reader, command_id, @option)

    assert {:ok, ^first} = Subs.update_community(f.community, f.reader, command_id, @option)
    assert original.condition_start == 1
    assert original.channel_start == 1
    assert count(f) == 1
    assert Repo.get_by!(CommandReceipt, command_id: command_id).operation_ref

    assert {:error, _} =
             Subs.update_community(f.community, f.reader, command_id, %{@option | action: :pause})

    assert {:error, _} = change(f, @option)
    assert {:error, _} = change(f, Map.put(@option, :user_id, f.owner.id))

    assert {:error, _} =
             Subs.update_community(
               f.community,
               f.owner,
               Ecto.UUID.generate(),
               intent(:cancel, original)
             )

    assert {:ok, ^original} = Subs.current_community(f.community, f.reader)

    assert {:ok, %{current: paused}} = change(f, intent(:pause, original))
    assert count(f) == 1
    assert paused.condition_id == original.condition_id
    assert is_nil(paused.condition_start)
    assert {:error, _} = change(f, intent(:resume, original))
    assert {:ok, %{current: resumed}} = change(f, intent(:resume, paused))
    assert resumed.active_period == original.active_period + 1
    assert resumed.condition_id == original.condition_id
    assert resumed.channel_generation == original.channel_generation
    assert resumed.condition_start == 3
    assert count(f) == 1

    cancel_id = Ecto.UUID.generate()
    cancel = intent(:cancel, resumed)

    assert {:ok, %{current: nil} = cancelled} =
             Subs.update_community(f.community, f.reader, cancel_id, cancel)

    assert {:ok, ^cancelled} = Subs.update_community(f.community, f.reader, cancel_id, cancel)
    assert count(f) == 0
    assert Repo.get!(Subscription, original.subscription_id).cancelled_at_boundary == 4
    assert Repo.get!(Condition, original.condition_id).ended_at_boundary == 4

    assert is_nil(
             Repo.get_by!(ConditionChannel, condition_id: original.condition_id).enabled_from_boundary
           )

    assert {:ok, %{current: renewed}} = change(f, @option)
    assert renewed.subscription_id != original.subscription_id
    assert renewed.condition_id != original.condition_id

    assert {:ok, %{current: ^renewed, receipt: receipt}} =
             Subs.update_community(f.community, f.reader, cancel_id, cancel)

    assert receipt == cancelled.receipt
    assert {:error, _} = change(f, cancel)
    assert count(f) == 1
    refute Repo.get_by(CommunitySubscriber, community_id: f.community.id, user_id: f.reader.id)
  end

  test "模块关闭阻断选择，重开只推进域，尊重本人暂停", f do
    assert {:ok, %{current: original}} = change(f, @option)

    assert {:ok, _} =
             CMS.Dashboard.update_for_operations(
               f.community,
               :enable,
               %{post: false},
               Ecto.UUID.generate()
             )

    assert {:ok, closed} = Subs.current_community(f.community, f.reader)
    assert is_nil(closed.module_start)

    assert {:error, _} =
             Subs.update_community(f.community, f.owner, Ecto.UUID.generate(), @option)

    assert {:ok, %{current: paused}} = change(f, intent(:pause, closed))
    assert {:error, _} = change(f, intent(:resume, paused))

    assert {:ok, _} =
             CMS.Dashboard.update_for_operations(
               f.community,
               :enable,
               %{post: true},
               Ecto.UUID.generate()
             )

    assert {:ok, reopened} = Subs.current_community(f.community, f.reader)
    assert reopened.post_generation == original.post_generation + 1
    assert reopened.module_start == reopened.boundary
    assert reopened.active_period == original.active_period
    assert reopened.channel_start == original.channel_start
    assert is_nil(reopened.condition_start)
    assert count(f) == 1
    assert {:ok, %{current: nil}} = change(f, intent(:cancel, reopened))
    assert count(f) == 0
  end

  test "回执重放复核当前 Gate，撤权后拒绝披露和变更", f do
    id = Ecto.UUID.generate()
    assert {:ok, %{current: chosen}} = Subs.update_community(f.community, f.reader, id, @option)
    lifecycle = Repo.get_by!(CommunityLifecycle, community_id: f.community.id)
    Repo.update!(CommunityLifecycle.changeset(lifecycle, %{state: :suspended}))
    assert {:error, _} = Subs.update_community(f.community, f.reader, id, @option)
    assert {:error, _} = change(f, intent(:cancel, chosen))
    assert count(f) == 1
    assert Repo.get!(Subscription, chosen.subscription_id).revision == 1
  end

  test "旧主动关系不推断选择，不允许新旧入口并写", f do
    Application.put_env(:groupher_server, :subs_community_commands, false)
    {:ok, legacy} = mock_community(f.owner)
    assert {:ok, _} = CMS.subscribe_to_community(legacy, f.reader, Ecto.UUID.generate())

    assert {:error, :subs_disabled} =
             Subs.update_community(legacy, f.reader, Ecto.UUID.generate(), @option)

    Application.put_env(:groupher_server, :subs_community_commands, true)
    assert {:error, _} = Subs.update_community(legacy, f.reader, Ecto.UUID.generate(), @option)
    assert is_nil(Repo.get(RuleDomain, legacy.ref))
    assert Repo.get_by!(CommunitySubscriber, community_id: legacy.id, user_id: f.reader.id)
    assert {:error, _} = CMS.subscribe_to_community(f.community, f.reader, Ecto.UUID.generate())
    refute Repo.get_by(CommunitySubscriber, community_id: f.community.id, user_id: f.reader.id)

    assert {:error, :subscription_command_required} =
             Subs.initialize_community_in_transaction(legacy.ref, true)
  end

  test "本人条件和模块各自推进，旧边界与其他社区不得复用", f do
    assert {:ok, %{current: original}} = change(f, @option)

    occurrence = %{
      community_ref: f.community.ref,
      rule_boundary: original.boundary,
      post_generation: original.post_generation,
      post_enabled_from_boundary: original.module_start
    }

    assert Subs.eligible?(original, occurrence)
    refute Subs.eligible?(original, %{occurrence | community_ref: Ecto.UUID.generate()})
    refute Subs.eligible?(original, %{occurrence | rule_boundary: 0})
    refute Subs.eligible?(original, %{occurrence | rule_boundary: nil})

    assert {:ok, %{current: paused}} = change(f, intent(:pause, original))
    refute Subs.eligible?(paused, occurrence)
    assert {:ok, %{current: resumed}} = change(f, intent(:resume, paused))
    refute Subs.eligible?(resumed, occurrence)
    refute Subs.eligible?(resumed, %{occurrence | rule_boundary: paused.boundary})
    assert Subs.eligible?(resumed, %{occurrence | rule_boundary: resumed.boundary})
    refute Subs.eligible?(resumed, %{occurrence | rule_boundary: resumed.boundary + 1})
  end

  test "回滚撤销关系、条件、渠道、人数与凭据", f do
    command_id = Ecto.UUID.generate()

    assert {:error, :forced_rollback} =
             Repo.transact_result(fn ->
               assert {:ok, %{current: current}} =
                        Subs.update_community(f.community, f.reader, command_id, @option)

               assert current.boundary == 1
               assert count(f) == 1
               {:error, :forced_rollback}
             end)

    assert count(f) == 0
    assert {:ok, nil} = Subs.current_community(f.community, f.reader)
    assert Repo.get!(RuleDomain, f.community.ref).boundary == 0
    refute Repo.get_by(CommandReceipt, command_id: command_id)
    refute Repo.get_by(Condition, community_ref: f.community.ref)
    refute Repo.get_by(Subscription, community_ref: f.community.ref)

    assert {:ok, %{current: new}} =
             Subs.update_community(f.community, f.reader, command_id, @option)

    assert new.boundary == 1
  end

  test "锁定域集合后按稳定引用获取边界，缺域拒绝", f do
    {:ok, other} = mock_community(f.owner)
    refs = [other.ref, f.community.ref]
    assert {:error, :transaction_required} = Subs.boundaries_in_transaction(refs)

    assert {:ok, rows} =
             Repo.transact_result(fn -> Subs.boundaries_in_transaction(refs ++ refs) end)

    assert Enum.sort(Map.keys(rows)) == Enum.sort(refs)

    assert {:error, :rule_domain_unverified} =
             Repo.transact_result(fn ->
               Subs.boundaries_in_transaction([Ecto.UUID.generate() | refs])
             end)
  end

  defp change(f, params) do
    Subs.update_community(f.community, f.reader, Ecto.UUID.generate(), params)
  end

  defp intent(action, current) do
    %{action: action, subscription_id: current.subscription_id, revision: current.revision}
  end

  defp count(f), do: Repo.get!(Community, f.community.id).subscribers_count
end
