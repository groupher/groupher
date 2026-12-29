defmodule GroupherServer.Performance.S2Revision do
  @moduledoc """
  在独立验收 VM 中复现 S2 的固定历史生产版本。
  本清单对应第二轮 S2 相对起始提交的 14 个生产差异文件，
  仅在差异完全一致且生产源码干净的 checkout 使用。
  第一轮历史报告使用其归档提交中的 13 文件清单。
  """
  import ExUnit.Assertions

  @baseline "d8ad327029b099ab87b95ca601c631ab4a3bb3d2"
  @round1 "b3a5099155053556cf1fc256a4205cb6669c67e1"
  @files ~w(
    groupher_server/accounts/profiles/persist.ex
    groupher_server/analysis/participation/persist.ex
    groupher_server/analysis/interaction_checkpoints.ex
    groupher_server/cms/communities/subscriptions/persist.ex
    groupher_server/cms/communities/subscriptions/setup.ex
    groupher_server/cms/communities.ex
    groupher_server/messaging/notices/persist.ex
    groupher_server/cms/outbox/interaction_dispatcher.ex
    groupher_server/cms/outbox/interaction_consumer.ex
    groupher_server/cms/outbox/interaction_progress.ex
    groupher_server/cms/outbox/interaction_queue.ex
    groupher_server/cms/interactions/consumers/analysis.ex
    groupher_server/cms/interactions/consumers/effects.ex
    groupher_server/cms/interactions/consumers/publications.ex
  )

  def load!(root) do
    {head, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: root)

    {dirty, 0} =
      System.cmd("git", ["diff", "HEAD", "--", "backend/api/lib", "backend/api/config"], cd: root)

    assert dirty == ""

    paths = Enum.map(@files, &"backend/api/lib/#{&1}")

    {changed, 0} =
      System.cmd(
        "git",
        ["diff", "--name-only", @baseline, "HEAD", "--", "backend/api/lib", "backend/api/config"],
        cd: root
      )

    assert Enum.sort(String.split(changed, "\n", trim: true)) == Enum.sort(paths)

    revision =
      case System.fetch_env!("INTERACTION_S2_REVISION") do
        "baseline" -> @baseline
        "round1" -> @round1
        "candidate" -> String.trim(head)
      end

    previous = Code.compiler_options()
    Code.compiler_options(ignore_module_conflict: true)

    try do
      modules =
        Enum.flat_map(paths, fn path ->
          {source, 0} = System.cmd("git", ["show", "#{revision}:#{path}"], cd: root)
          expected_source = digest(source)

          for {module, binary} <- Code.compile_string(source, Path.join(root, path)) do
            {:ok, {^module, md5}} = :beam_lib.md5(binary)
            assert module.module_info(:md5) == md5

            %{
              module: Atom.to_string(module),
              source: path,
              source_sha256: expected_source,
              beam_sha256: digest(binary)
            }
          end
        end)

      %{sha: revision, checkout_sha: String.trim(head), loaded_modules: modules}
    after
      Code.compiler_options(Map.to_list(previous))
    end
  end

  defp digest(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
end
