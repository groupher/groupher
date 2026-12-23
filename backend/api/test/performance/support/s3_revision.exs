defmodule GroupherServer.Performance.S3Revision do
  @moduledoc false

  @baseline "e8d375fb03a5929ff3dbd486542618bd6b483332"
  @initial_candidate "d2ce44a33c70369386c00ec9b31fe33fd410446e"
  @candidate "68ca18eb2e6e4d82b1c86840776e355bbce5d98d"
  @production ~w(backend/api/lib backend/api/config backend/api/priv backend/api/mix.exs backend/api/mix.lock)
  @changed ~w(
    groupher_server/cms/comments/request_community.ex
    groupher_server/cms/communities/enable.ex
    groupher_server/cms/gate/access/check.ex
    groupher_server/cms/gate/access/query.ex
    groupher_server/cms/gate/access.ex
    groupher_server/cms/gate.ex
    groupher_server/cms/interactions/projection/async_read.ex
    groupher_server/cms/interactions/projection/query.ex
    groupher_server/cms/interactions/projection.ex
    groupher_server/cms/interactions/events.ex
    groupher_server/cms/interactions/reactions/emotion.ex
    groupher_server/cms/interactions/reactions/upvote.ex
    groupher_server/cms/interactions/command_result.ex
    groupher_server/cms/interactions.ex
    groupher_server/cms.ex
    groupher_server/accounts/collect_folders/command_result.ex
    groupher_server/accounts/collect_folders/persist.ex
    groupher_server_web/schema/helper/mutations.ex
    groupher_server_web/schema/account/account_mutations.ex
  )
  @macro_consumers ~w(
    groupher_server_web/schema/cms/mutations/post.ex
    groupher_server_web/schema/cms/mutations/blog.ex
    groupher_server_web/schema/cms/mutations/changelog.ex
    groupher_server_web/schema/cms/mutations/doc.ex
    groupher_server_web/schema/cms/spec.ex
    groupher_server_web/schema/account/spec.ex
    groupher_server_web/schema.ex
  )

  def load! do
    root = git!(["rev-parse", "--show-toplevel"]) |> String.trim()
    checkout = git!(["rev-parse", "HEAD"], root) |> String.trim()
    verify_checkout!(root)

    revision =
      case System.fetch_env!("INTERACTION_S3_REVISION") do
        "baseline" -> @baseline
        "initial_candidate" -> @initial_candidate
        "candidate" -> @candidate
      end

    previous = Code.compiler_options()
    Code.compiler_options(ignore_module_conflict: true)

    try do
      modules =
        Enum.flat_map(@changed ++ @macro_consumers, fn file ->
          path = "backend/api/lib/" <> file
          source = git!(["show", "#{revision}:#{path}"], root)

          for {module, binary} <- Code.compile_string(source, Path.join(root, path)) do
            {:ok, {^module, md5}} = :beam_lib.md5(binary)
            %{module: module, source: path, source_sha256: digest(source), beam_md5: md5}
          end
        end)

      loaded_modules =
        Enum.map(modules, fn evidence ->
          true = evidence.module.module_info(:md5) == evidence.beam_md5

          %{evidence | beam_md5: Base.encode16(evidence.beam_md5, case: :lower)}
          |> Map.update!(:module, &Atom.to_string/1)
        end)

      %{sha: revision, checkout_sha: checkout, loaded_modules: loaded_modules}
    after
      Code.compiler_options(Map.to_list(previous))
    end
  end

  defp verify_checkout!(root) do
    # Only the documented production differences can be replaced in this VM.
    paths = Enum.map(@changed, &("backend/api/lib/" <> &1))

    for revision <- [@initial_candidate, @candidate] do
      changed = git!(["diff", "--name-only", @baseline, revision, "--" | @production], root)
      true = Enum.sort(String.split(changed, "\n", trim: true)) == Enum.sort(paths)
    end

    unless git!(["status", "--porcelain", "--untracked-files=all", "--" | @production], root) ==
             "" and
             git!(["diff", @candidate, "--" | @production], root) == "" do
      raise "S3 measurement requires clean production sources matching #{@candidate}"
    end
  end

  defp git!(args, root \\ File.cwd!()) do
    {output, 0} = System.cmd("git", args, cd: root)
    output
  end

  defp digest(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
end
