defmodule GroupherServer.Performance.S1Revision do
  @moduledoc false

  @baseline "f5d4d2ba1d98637e1199c1349cfef58de2cf87d0"
  @candidate "9d15b39240c8af29dcde2b9fe8bcf9086e49e408"
  @files ~w(
    groupher_server/cms/interactions/projection/async_read.ex
    groupher_server/cms/interactions/projection/query.ex
    groupher_server/cms/interactions/projection.ex
    groupher_server/cms/article_stats.ex
    groupher_server/cms/interactions/command_result.ex
    groupher_server/cms/interactions.ex
    groupher_server_web/schema/helper/mutations.ex
    groupher_server_web/schema/cms/mutations/post.ex
    groupher_server_web/schema.ex
  )

  # Load the exact Git sources into this isolated test VM, without modifying
  # tracked files or the normal compiled BEAM cache. Recompile the Post macro
  # consumer and the root Absinthe schema because middleware is compiled in.
  def load! do
    case System.get_env("INTERACTION_S1_REVISION", "candidate") do
      "candidate" ->
        paths = Enum.map(@files, &(":(top)backend/api/lib/" <> &1))
        {_, 0} = System.cmd("git", ["diff", "--exit-code", @candidate, "--" | paths])
        @candidate

      "baseline" ->
        previous = Code.compiler_options()
        Code.compiler_options(ignore_module_conflict: true)

        try do
          Enum.each(@files, fn file ->
            path = "backend/api/lib/" <> file
            {source, 0} = System.cmd("git", ["show", "#{@baseline}:#{path}"])
            Code.compile_string(source, Path.expand("lib/" <> file))
          end)
        after
          Code.compiler_options(Map.to_list(previous))
        end

        @baseline

      value ->
        raise "Unknown S1 revision #{inspect(value)}"
    end
  end
end
