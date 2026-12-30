defmodule GroupherServer.Test.Activity.DocPublicationBatchTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Activity
  alias Activity.Model.DocLog

  setup do
    {site, first, _, actor} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, actor)

    entries =
      [second, first]
      |> Enum.with_index(4)
      |> Enum.map(fn {doc, index} ->
        public = Repo.get!(CMS.Model.ArticlePublic, doc.id)

        binding =
          Repo.get_by!(CMS.Model.ArticleBinding, article_id: doc.id, community_id: site.id)

        %{
          article_id: doc.id,
          community_id: site.id,
          inner_id: binding.inner_id,
          title: public.title,
          snapshot_id: public.snapshot_id,
          operation_index: index
        }
      end)

    %{actor: actor, entries: entries, operation: Ecto.UUID.generate()}
  end

  test "批量事件与逐篇发布的身份、载荷及顺序一致", ctx do
    assert {:ok, :pass} = append(ctx, [])
    assert {:ok, :pass} = append(ctx, ctx.entries)
    logs = Repo.all_by(DocLog, operation_ref: ctx.operation) |> Enum.sort_by(& &1.record_sequence)
    assert length(logs) == 2

    for {row, entry} <- Enum.zip(logs, ctx.entries) do
      assert row.article_id == entry.article_id
      assert row.action == :published
      assert row.operation_index == entry.operation_index
      assert row.metadata == %{"snapshot_id" => entry.snapshot_id}
      assert row.subject_snapshot == %{"title" => entry.title, "inner_id" => entry.inner_id}

      assert row.event_ref ==
               Activity.EventRef.derive(
                 {ctx.operation, :doc, entry.article_id, entry.article_id, :published,
                  entry.operation_index}
               )

      assert row.actor_snapshot["login"] == ctx.actor.login
      assert row.source == :api
      assert row.outcome == :allowed
    end
  end

  test "后项校验失败时整批拒绝", ctx do
    [first, last] = ctx.entries

    assert {:error, %{reason: :invalid_operation_index}} =
             append(ctx, [first, %{last | operation_index: -1}])

    assert Repo.all_by(DocLog, operation_ref: ctx.operation) == []
  end

  test "重复事件拒绝并回滚同批其他写入", ctx do
    [first, last] = ctx.entries
    assert {:ok, :pass} = append(ctx, [last])
    assert {:error, %{reason: :duplicate_event}} = append(ctx, [first, last])
    assert [%{article_id: id}] = Repo.all_by(DocLog, operation_ref: ctx.operation)
    assert id == last.article_id
  end

  defp append(ctx, entries) do
    Repo.transact_result(fn ->
      Activity.log_doc_publications_batch(entries, ctx.actor, ctx.operation)
    end)
  end
end
