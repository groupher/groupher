defmodule GroupherServer.Performance.S3Revision do
  @moduledoc false

  @baseline "e8d375fb03a5929ff3dbd486542618bd6b483332"
  @candidate "d2ce44a33c70369386c00ec9b31fe33fd410446e"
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
    case System.get_env("INTERACTION_S3_REVISION", "candidate") do
      "candidate" ->
        @candidate

      "baseline" ->
        verify_changed_files!()
        # Keep the candidate checkout and BEAM cache intact; replace modules only in this VM.
        previous = Code.compiler_options()
        Code.compiler_options(ignore_module_conflict: true)

        try do
          for file <- @changed ++ @macro_consumers do
            {source, 0} = System.cmd("git", ["show", "#{@baseline}:backend/api/lib/#{file}"])
            Code.compile_string(source, Path.expand("lib/" <> file))
          end
        after
          Code.compiler_options(Map.to_list(previous))
        end

        @baseline
    end
  end

  defp verify_changed_files! do
    {changed, 0} =
      System.cmd("git", ["diff", "--name-only", @baseline, @candidate, "--", "lib"],
        cd: File.cwd!()
      )

    paths = Enum.map(@changed, &("backend/api/lib/" <> &1))
    true = Enum.sort(String.split(changed, "\n", trim: true)) == Enum.sort(paths)
  end
end
