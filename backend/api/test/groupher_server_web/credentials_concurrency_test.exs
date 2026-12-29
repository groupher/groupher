defmodule GroupherServerWeb.CredentialsConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias GroupherServer.{Accounts, Auth, CMS, Repo}
  alias Ecto.Adapters.SQL.Sandbox
  alias Accounts.Model.{Credential, CredentialGrant}
  alias CMS.Model.CommunityAdmin

  test "revoke rechecks the current Lord after waiting for the credential lock" do
    Sandbox.unboxed_run(Repo, fn ->
      parent = self()

      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      {:ok, successor} = db_insert(:user)

      insert_admin!(actor, community, true)
      insert_admin!(successor, community, false)

      {:ok, %{credential: credential}} =
        Accounts.Credentials.create(
          :api,
          owner,
          "race",
          [%{community_id: community.id, permissions: %{"analysis.web.read" => true}}],
          DateTime.add(DateTime.utc_now(), 3600),
          "race-create"
        )

      locker =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transaction(fn ->
              Repo.one!(from(c in Credential, where: c.id == ^credential.id, lock: "FOR UPDATE"))

              send(parent, {:credential_locked, self()})

              receive do
                :release -> :ok
              after
                10_000 -> Repo.rollback(:timeout)
              end
            end)
          end)
        end)

      assert_receive {:credential_locked, locker_pid}, 5_000

      revoke =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, :revoke_started)
            Accounts.Credentials.revoke(credential, actor.id, "race-revoke")
          end)
        end)

      assert_receive :revoke_started, 5_000
      assert Task.yield(revoke, 200) == nil

      transfer_lord!(actor, successor, community)
      send(locker_pid, :release)

      assert {:ok, :ok} = Task.await(locker, 5_000)
      assert {:error, :permission_denied} = Task.await(revoke, 5_000)
      refute Repo.get!(Credential, credential.id).revoked_at
    end)
  end

  for mode <- [:identity, :community, :revoke] do
    @mode mode
    test "#{@mode} waits for the Lord membership before committing" do
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, lord} = db_insert(:user)
        {:ok, community} = mock_community(lord)
        {:ok, owner} = db_insert(:user)
        insert_admin!(owner, community, true)

        grants =
          if @mode == :identity, do: [], else: [%{community_id: community.id, permissions: %{}}]

        create = fn user ->
          Accounts.create_credential(
            :mcp,
            user,
            "race",
            grants,
            DateTime.add(DateTime.utc_now(), 3600),
            Ecto.UUID.generate()
          )
        end

        {:ok, %{credential: credential}} = create.(owner)
        parent = self()

        row =
          from(m in CommunityAdmin,
            where: m.user_id == ^lord.id and m.community_id == ^community.id
          )

        {:ok, pending} =
          Repo.transaction(fn ->
            Repo.update_all(row, set: [is_lord: false])

            pending =
              Task.async(fn ->
                Sandbox.unboxed_run(Repo, fn ->
                  send(
                    parent,
                    {:started, Repo.one!(select(row, [], fragment("pg_backend_pid()")))}
                  )

                  if @mode == :revoke do
                    Accounts.Credentials.revoke(credential, lord.id, "race")
                  else
                    create.(lord)
                  end
                end)
              end)

            assert_receive {:started, pid}, 5000
            await_lock_wait!(row, pid, System.monotonic_time(:millisecond) + 5000)
            pending
          end)

        assert {:error, :permission_denied} = Task.await(pending)
        refute Repo.get!(Credential, credential.id).revoked_at
        refute Repo.exists?(from(c in Credential, where: c.user_id == ^lord.id))
      end)
    end
  end

  test "creation holds the Lord membership until the transaction commits" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, lord} = db_insert(:user)
      {:ok, community} = mock_community(lord)
      {:ok, successor} = db_insert(:user)
      insert_admin!(successor, community, false)

      row =
        from(m in CommunityAdmin,
          where: m.user_id == ^lord.id and m.community_id == ^community.id
        )

      parent = self()

      {:ok, pending} =
        Repo.transaction(fn ->
          assert {:ok, _} =
                   Accounts.create_credential(
                     :mcp,
                     lord,
                     "identity",
                     [],
                     DateTime.add(DateTime.utc_now(), 3600),
                     Ecto.UUID.generate()
                   )

          pending =
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                send(
                  parent,
                  {:handover, Repo.one!(select(row, [], fragment("pg_backend_pid()")))}
                )

                transfer_lord!(lord, successor, community)
              end)
            end)

          assert_receive {:handover, pid}, 5000
          await_lock_wait!(row, pid, System.monotonic_time(:millisecond) + 5000)
          pending
        end)

      assert {:ok, _} = Task.await(pending)
      refute admin_row!(lord, community).is_lord
    end)
  end

  test "creation checks all requested Lord memberships in one ordered SQL query" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, lord} = db_insert(:user)
      {:ok, first} = mock_community(lord)
      {:ok, second} = mock_community(lord)
      {:ok, unrelated} = db_insert(:user)
      {:ok, third} = mock_community(unrelated)

      event = Repo.config()[:telemetry_prefix] ++ [:query]
      handler = make_ref()

      :ok =
        :telemetry.attach(
          handler,
          event,
          fn _, _, %{query: sql}, caller ->
            if self() == caller and
                 String.contains?(sql, ~s(FROM "cms"."communities_admins")) and
                 String.ends_with?(sql, "FOR SHARE") do
              send(caller, {handler, sql})
            end
          end,
          self()
        )

      create = fn communities ->
        grants = Enum.map(communities, &%{community_id: &1.id, permissions: %{}})

        Accounts.create_credential(
          :mcp,
          lord,
          "multi-community",
          grants,
          DateTime.add(DateTime.utc_now(), 3600),
          Ecto.UUID.generate()
        )
      end

      try do
        assert {:ok, %{credential: credential}} = create.([second, first])
        assert Enum.sort(Enum.map(credential.grants, & &1.community_id)) == [first.id, second.id]
        assert_received {^handler, lock_query}
        assert lock_query =~ ~r/ORDER BY \w+\."community_id" FOR SHARE$/
        refute_received {^handler, _}

        assert {:error, :permission_denied} = create.([third, first])
        assert_received {^handler, ^lock_query}
        refute_received {^handler, _}
        assert Repo.aggregate(from(c in Credential, where: c.user_id == ^lord.id), :count) == 1
      after
        :telemetry.detach(handler)
      end
    end)
  end

  for action <- [:add, :update, :revoke] do
    @action action
    test "grant #{@action} rechecks its authority after a Lord handover" do
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, lord} = db_insert(:user)
        {:ok, community} = mock_community(lord)
        {:ok, successor} = db_insert(:user)
        insert_admin!(successor, community, false)

        # Only revoke permits a non-owner Lord. An owner could still revoke after handover.
        {:ok, other_owner} = db_insert(:user)
        owner = if @action == :revoke, do: other_owner, else: lord
        if @action == :revoke, do: insert_admin!(owner, community, true)
        original = %{"analysis.web.read" => true}

        grants =
          if @action == :add, do: [], else: [%{community_id: community.id, permissions: original}]

        {:ok, %{credential: credential}} =
          Accounts.create_credential(
            :mcp,
            owner,
            "handover",
            grants,
            DateTime.add(DateTime.utc_now(), 3600),
            Ecto.UUID.generate()
          )

        args = %{id: credential.id, community: community.slug, permissions: %{}}
        parent = self()
        row = from(c in Credential, where: c.id == ^credential.id)

        {:ok, pending} =
          Repo.transaction(fn ->
            Repo.one!(lock(row, "FOR UPDATE"))

            pending =
              Task.async(fn ->
                Sandbox.unboxed_run(Repo, fn ->
                  pid = Repo.one!(select(row, [], fragment("pg_backend_pid()")))
                  send(parent, {:grant_started, pid})
                  manage(@action, lord, args)
                end)
              end)

            assert_receive {:grant_started, pid}, 5000
            await_lock_wait!(row, pid, System.monotonic_time(:millisecond) + 5000)

            handover =
              Task.async(fn ->
                Sandbox.unboxed_run(Repo, fn -> transfer_lord!(lord, successor, community) end)
              end)

            assert {:ok, _} = Task.await(handover)
            pending
          end)

        assert {:error, %{reason: :permission_denied}} = Task.await(pending)

        grant =
          Repo.get_by(CredentialGrant, credential_id: credential.id, community_id: community.id)

        if @action == :add do
          assert is_nil(grant)
        else
          assert grant.permissions == original
        end

        if @action != :revoke do
          assert {:ok, _} = transfer_lord!(successor, owner, community)
        end

        assert {:ok, _} = manage(@action, owner, args)
      end)
    end
  end

  test "handover waits on the acting Lord's membership until the grant update commits" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      {:ok, successor} = db_insert(:user)
      insert_admin!(successor, community, false)
      permissions = %{"analysis.web.read" => true}

      {:ok, %{credential: credential}} =
        Accounts.create_credential(
          :mcp,
          owner,
          "membership lock",
          [%{community_id: community.id, permissions: permissions}],
          DateTime.add(DateTime.utc_now(), 3600),
          Ecto.UUID.generate()
        )

      row = from(c in Credential, where: c.id == ^credential.id)
      parent = self()

      prepare = fn :mcp, ^permissions ->
        handover =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              pid = Repo.one!(select(row, [], fragment("pg_backend_pid()")))
              send(parent, {:handover_started, pid})
              transfer_lord!(owner, successor, community)
            end)
          end)

        assert_receive {:handover_started, pid}, 5000
        await_lock_wait!(row, pid, System.monotonic_time(:millisecond) + 5000)
        send(parent, {:handover_task, handover})
        {:ok, %{}}
      end

      assert {:ok, _} =
               Accounts.update_credential_grant(
                 credential,
                 community,
                 prepare,
                 owner.id,
                 Ecto.UUID.generate()
               )

      assert_receive {:handover_task, handover}
      assert {:ok, _} = Task.await(handover)
      assert Repo.get_by!(CredentialGrant, credential_id: credential.id).permissions == %{}
      refute admin_row!(owner, community).is_lord
    end)
  end

  @open_actions %{api: [], mcp: ["analysis.web.read"]}
  defp manage(:add, user, args), do: Auth.add_credential_grant(user, args, @open_actions)
  defp manage(:update, user, args), do: Auth.update_credential_grant(user, args, @open_actions)

  defp manage(:revoke, user, args), do: Auth.revoke_credential_grant(user, args)

  defp await_lock_wait!(row, pid, deadline) do
    blocked = select(row, [], fragment("pg_backend_pid() = ANY(pg_blocking_pids(?::int))", ^pid))

    unless Repo.one!(blocked) do
      assert System.monotonic_time(:millisecond) < deadline,
             "expected the second transaction to wait on this connection"

      Process.sleep(10)
      await_lock_wait!(row, pid, deadline)
    end
  end

  defp insert_admin!(user, community, lord?) do
    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      user_id: user.id,
      community_id: community.id,
      is_lord: lord?,
      permissions: %{},
      revision: 1
    })
    |> Repo.insert!()
  end

  defp transfer_lord!(from, to, community) do
    Repo.transaction(fn ->
      from
      |> admin_row!(community)
      |> CommunityAdmin.changeset(%{is_lord: false})
      |> Repo.update!()

      to
      |> admin_row!(community)
      |> CommunityAdmin.changeset(%{is_lord: true})
      |> Repo.update!()
    end)
  end

  defp admin_row!(user, community) do
    Repo.get_by!(CommunityAdmin, user_id: user.id, community_id: community.id)
  end
end
