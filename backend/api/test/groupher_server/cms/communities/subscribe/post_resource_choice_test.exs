defmodule GroupherServer.Test.Subs.PostResourceChoice do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo, Subs}
  alias CMS.Model.{Community, PostPublication}
  alias Subs.Commands.UpdatePost

  setup do
    for key <- [:post_publication_joint, :subs_community_commands] do
      old = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {:ok, author} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, site} = mock_community(author)
    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: author}})

    assert {:ok, post} =
             create_published_article(site, :post, attrs, author,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    %{site: site, reader: reader, post: post, fact: fact}
  end

  test "邮件授权独立于站内，撤销后再启用不追认旧发生", f do
    input = %{
      scope_ref: f.fact.scope_ref,
      option: :post_comment,
      subscription_id: 0,
      revision: 0,
      action: :select
    }

    assert {:ok, %{current: selected}} = change_post(f, input)
    refute selected.email_enabled
    input = %{input | subscription_id: selected.subscription_id, revision: selected.revision}
    assert {:ok, %{current: enabled}} = change_post(f, %{input | action: :enable_email})
    assert enabled.email_enabled
    assert enabled.channel_generation == selected.channel_generation
    assert {:error, _} = change_post(f, %{input | action: :disable_email})
    input = %{input | revision: enabled.revision}
    assert {:ok, %{current: disabled}} = change_post(f, %{input | action: :disable_email})
    refute disabled.email_enabled

    assert {:ok, %{current: renewed}} =
             change_post(f, %{input | action: :enable_email, revision: disabled.revision})

    assert renewed.email_enabled

    channel =
      Repo.get_by!(Subs.Model.ConditionChannel,
        condition_id: selected.condition_id,
        channel_type: :email
      )

    assert channel.generation == 2
    assert channel.enabled_from_boundary > enabled.boundary
  end

  test "原范围本人选项、回执、暂停恢复和取消重订不改变社区人数", f do
    input = %{
      scope_ref: f.fact.scope_ref,
      option: :post_comment,
      subscription_id: 0,
      revision: 0,
      action: :select
    }

    id = Ecto.UUID.generate()

    assert {:ok, %{current: initial, receipt: receipt}} =
             UpdatePost.execute(f.post, f.reader, id, input)

    assert {:error, _} =
             UpdatePost.execute(f.post, f.reader, id, %{input | option: :post_solution})

    assert {:error, _} =
             UpdatePost.execute(f.post, f.reader, Ecto.UUID.generate(), %{
               input
               | scope_ref: input.scope_ref + 1
             })

    assert {:ok, %{current: solution}} = change_post(f, %{input | option: :post_solution})
    refute solution.condition_id == initial.condition_id
    assert {:ok, 0} = Subs.Query.count(f.site.ref)
    assert {:ok, nil} = Subs.Query.current(f.site.ref, f.reader.id)
    assert {:ok, memberships} = Subs.community_memberships([f.site.ref], f.reader.id)
    refute MapSet.member?(memberships, f.site.ref)
    assert Repo.get!(Community, f.site.id).subscribers_count == f.site.subscribers_count

    request = %{
      input
      | subscription_id: initial.subscription_id,
        revision: initial.revision,
        action: :pause
    }

    assert {:ok, %{current: paused}} = change_post(f, request)
    assert is_nil(paused.condition_start)
    assert {:error, _} = change_post(f, request)

    assert {:ok, %{current: resumed}} =
             change_post(f, %{request | action: :resume, revision: paused.revision})

    assert resumed.active_period == initial.active_period + 1
    assert resumed.condition_start > initial.condition_start

    assert {:ok, %{current: ^resumed, receipt: ^receipt}} =
             UpdatePost.execute(f.post, f.reader, id, input)

    assert {:ok, %{current: nil}} =
             change_post(f, %{request | action: :cancel, revision: resumed.revision})

    assert {:ok, %{current: next}} = change_post(f, input)
    refute next.condition_id == initial.condition_id

    assert {:ok, current} =
             Subs.Query.current(f.site.ref, f.reader.id, f.fact.scope_ref, :post_solution)

    assert Map.delete(current, :boundary) == Map.delete(solution, :boundary)

    assert {:ok, []} =
             Subs.Query.resource_candidates(
               Map.merge(f.fact, %{option_type: :post_comment, rule_boundary: initial.boundary}),
               0,
               3
             )
  end

  defp change_post(f, params) do
    UpdatePost.execute(f.post, f.reader, Ecto.UUID.generate(), params)
  end
end
